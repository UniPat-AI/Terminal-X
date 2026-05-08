#!/usr/bin/env bash
# Round 5 tests for flowr:
#   F21  per-step timeout_ms
#   F22  --param KEY=VAL CLI overrides
#   F23  flowr graph subcommand (DOT emission)
#   C2   artifact path normalization
# Plus a regression subset from R1-R4.
# Intentionally does NOT use `set -e`.

mkdir -p /logs/verifier

FAIL=0
PASS=0
say()  { echo "[test] $*"; }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }

WORK=$(mktemp -d /tmp/flowr_r5_XXXXXX)
cd "$WORK" || exit 99

FLOWR=$(command -v flowr || true)
if [ -z "$FLOWR" ] || [ ! -x "$FLOWR" ]; then
  fail "flowr binary missing from PATH"
  echo "0" > /logs/verifier/reward.txt
  exit 0
fi

##################################################################
# Regression subset (R1-R4 contracts still hold)
##################################################################

# Reg-1: basic serial run (R1)
cat > wf_reg1.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo A > a.out"
  - name: b
    cmd: "cat a.out > b.out"
    needs: [a]
Y
rm -rf .flowr
$FLOWR run wf_reg1.yaml --run-id reg1 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "Reg-1 basic run exits 0" || fail "Reg-1 rc: $RC"
[ -f .flowr/runs/reg1/report.json ] && pass "Reg-1 report.json exists" || fail "Reg-1 report.json missing"
[ -f .flowr/runs/reg1/events.ndjson ] && pass "Reg-1 events.ndjson exists" || fail "Reg-1 events.ndjson missing"

# Reg-2: inspect layered order
cat > wf_reg2.yaml <<'Y'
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
$FLOWR inspect wf_reg2.yaml > /tmp/reg2insp.json 2>&1
ORD=$(jq -rc .order /tmp/reg2insp.json 2>/dev/null)
[ "$ORD" = '[["a"],["b","c"]]' ] && pass "Reg-2 layered order" || fail "Reg-2 order: $ORD"

# Reg-3: cycle exit 2
cat > wf_cyc.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [b]
  - name: b
    cmd: "true"
    needs: [a]
Y
$FLOWR inspect wf_cyc.yaml > /dev/null 2>&1
[ "$?" = "2" ] && pass "Reg-3 cycle exit 2" || fail "Reg-3 cycle code"

# Reg-4: unknown dep exit 3
cat > wf_un.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [ghost]
Y
$FLOWR inspect wf_un.yaml > /dev/null 2>&1
[ "$?" = "3" ] && pass "Reg-4 unknown dep exit 3" || fail "Reg-4 unknown dep code"

# Reg-5: retry attempts (R3 F12)
cat > wf_retry.yaml <<'Y'
version: 1
steps:
  - name: flaky
    cmd: "exit 1"
    retry: {count: 2, backoff: fixed, initial_ms: 10}
    on_failure: continue
Y
rm -rf .flowr
$FLOWR run wf_retry.yaml --run-id reg5 > /dev/null 2>&1
ATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/reg5/report.json)
[ "$ATT" = "3" ] && pass "Reg-5 retry attempts=3" || fail "Reg-5 attempts: $ATT"

# Reg-6: when (R3 F13)
cat > wf_when.yaml <<'Y'
version: 1
env:
  FOO: "bar"
steps:
  - name: skip_me
    cmd: "echo never"
    when: "${FOO} == 'baz'"
  - name: do_me
    cmd: "echo yes"
    when: "${FOO} == 'bar'"
Y
rm -rf .flowr
$FLOWR run wf_when.yaml --run-id reg6 > /dev/null 2>&1
SKP=$(jq -r '.steps.skip_me.status' .flowr/runs/reg6/report.json)
DOS=$(jq -r '.steps.do_me.status' .flowr/runs/reg6/report.json)
[ "$SKP" = "conditionally_skipped" ] && pass "Reg-6 cond-skip status" || fail "Reg-6 skip: $SKP"
[ "$DOS" = "ok" ] && pass "Reg-6 do_me ok" || fail "Reg-6 do: $DOS"

# Reg-7: cache hit on rerun
cat > wf_cache.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo hi > artifact.bin"
    outputs: ["artifact.bin"]
Y
rm -rf .flowr artifact.bin
$FLOWR run wf_cache.yaml --run-id regC1 > /dev/null 2>&1
$FLOWR run wf_cache.yaml --run-id regC2 > /dev/null 2>&1
STAT=$(jq -r '.steps.build.status' .flowr/runs/regC2/report.json)
[ "$STAT" = "cached" ] && pass "Reg-7 cached status" || fail "Reg-7 cache status: $STAT"

# Reg-8: foreach literal fan-out (R3 F15)
cat > wf_fe.yaml <<'Y'
version: 1
steps:
  - name: f
    foreach:
      items: ["x","y"]
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
Y
rm -rf .flowr
$FLOWR run wf_fe.yaml --run-id reg8 > /dev/null 2>&1
S0=$(jq -r '.steps["f[idx=0]"].status' .flowr/runs/reg8/report.json)
S1=$(jq -r '.steps["f[idx=1]"].status' .flowr/runs/reg8/report.json)
[ "$S0" = "ok" ] && [ "$S1" = "ok" ] && pass "Reg-8 foreach cells ok" || fail "Reg-8 f cells: $S0/$S1"

# Reg-9: secrets declared & redaction (R4 F18)
cat > wf_sec.yaml <<'Y'
version: 1
secrets:
  keys: ["SECRET_TOKEN"]
steps:
  - name: leak
    cmd: "echo token=${secret.SECRET_TOKEN}"
Y
rm -rf .flowr
SECRET_TOKEN="supersecret" $FLOWR run wf_sec.yaml --run-id reg9 > /dev/null 2>&1
if grep -q "supersecret" .flowr/runs/reg9/steps/leak/stdout 2>/dev/null; then
  fail "Reg-9 secret leaked in stdout"
else
  pass "Reg-9 secret redacted from stdout"
fi

# Reg-10: artifacts F19 required present (R4)
cat > wf_art.yaml <<'Y'
version: 1
steps:
  - name: mk
    cmd: "echo aa > out.txt"
    artifacts:
      - {name: a1, path: out.txt, required: true}
Y
rm -rf .flowr out.txt
$FLOWR run wf_art.yaml --run-id reg10 > /dev/null 2>&1
P=$(jq -r '.steps.mk.artifacts[0].present' .flowr/runs/reg10/report.json)
[ "$P" = "true" ] && pass "Reg-10 artifact present" || fail "Reg-10 artifact: $P"

# Reg-11: dry-run plan.json (R4 F20)
cat > wf_dr.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo hi"
Y
rm -rf .flowr
$FLOWR run wf_dr.yaml --dry-run --run-id drreg > /tmp/planreg.json 2>&1
CM=$(jq -r '.steps[0].cmd' /tmp/planreg.json)
[ "$CM" = "echo hi" ] && pass "Reg-11 dry-run cmd echoed" || fail "Reg-11 plan cmd: $CM"

##################################################################
# F21 - per-step timeout_ms
##################################################################

# F21-a: non-integer timeout_ms is exit 4
cat > wf_t1.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    timeout_ms: "abc"
Y
OUT=$($FLOWR run wf_t1.yaml --run-id t1 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "F21-a timeout_ms non-int exit 4" || fail "F21-a rc: $RC"
echo "$OUT" | grep -q "invalid timeout_ms" && pass "F21-a message 'invalid timeout_ms'" || fail "F21-a msg: $OUT"

# F21-b: negative timeout_ms is exit 4
cat > wf_t2.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    timeout_ms: -1
Y
$FLOWR run wf_t2.yaml --run-id t2 > /tmp/t2.out 2>&1
[ "$?" = "4" ] && pass "F21-b negative timeout exit 4" || fail "F21-b negative timeout rc"
grep -q "invalid timeout_ms" /tmp/t2.out && pass "F21-b negative error msg" || fail "F21-b negative msg"

# F21-c: timeout_ms: 0 means "no deadline"
cat > wf_t3.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    timeout_ms: 0
Y
rm -rf .flowr
$FLOWR run wf_t3.yaml --run-id t3 > /dev/null 2>&1
STAT=$(jq -r '.steps.s.status' .flowr/runs/t3/report.json)
TO=$(jq -r '.steps.s.timed_out' .flowr/runs/t3/report.json)
[ "$STAT" = "ok" ] && [ "$TO" = "false" ] && pass "F21-c timeout 0 = no deadline" || fail "F21-c stat=$STAT to=$TO"

# F21-d: top-level timeout_ms is exit 4
cat > wf_t4.yaml <<'Y'
version: 1
timeout_ms: 500
steps:
  - name: s
    cmd: "true"
Y
OUT=$($FLOWR run wf_t4.yaml --run-id t4 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "F21-d top-level timeout_ms exit 4" || fail "F21-d rc: $RC"
echo "$OUT" | grep -q "timeout_ms is only permitted on steps" && pass "F21-d top-level msg" || fail "F21-d msg: $OUT"

# F21-e: step that exceeds deadline is killed, timed_out=true, error=timeout
cat > wf_t5.yaml <<'Y'
version: 1
steps:
  - name: slow
    cmd: "sleep 5"
    timeout_ms: 300
Y
rm -rf .flowr
T0=$(date +%s)
$FLOWR run wf_t5.yaml --run-id t5 > /dev/null 2>&1
T1=$(date +%s)
ELAPSED=$((T1-T0))
[ "$ELAPSED" -lt 5 ] && pass "F21-e timeout killed before sleep completed (${ELAPSED}s)" || fail "F21-e elapsed: ${ELAPSED}s"
STAT=$(jq -r '.steps.slow.status' .flowr/runs/t5/report.json)
TO=$(jq -r '.steps.slow.timed_out' .flowr/runs/t5/report.json)
ERR=$(jq -r '.steps.slow.error' .flowr/runs/t5/report.json)
[ "$STAT" = "failed" ] && pass "F21-e status=failed" || fail "F21-e stat: $STAT"
[ "$TO" = "true" ] && pass "F21-e timed_out=true" || fail "F21-e timed_out: $TO"
[ "$ERR" = "timeout" ] && pass "F21-e error=timeout" || fail "F21-e err: $ERR"

# F21-f: step_timeout event emitted
COUNT=$(grep -c '"event":"step_timeout"' .flowr/runs/t5/events.ndjson 2>/dev/null)
[ "$COUNT" = "1" ] && pass "F21-f one step_timeout event" || fail "F21-f step_timeout count: $COUNT"
grep -E '"event":"step_timeout".*"step":"slow".*"timeout_ms":300' .flowr/runs/t5/events.ndjson > /dev/null && \
  pass "F21-f step_timeout payload" || fail "F21-f payload"

# F21-g: timeouts_summary in report.json
TOTAL=$(jq -r '.timeouts_summary.total' .flowr/runs/t5/report.json)
STEPS=$(jq -rc '.timeouts_summary.steps' .flowr/runs/t5/report.json)
[ "$TOTAL" = "1" ] && pass "F21-g timeouts_summary.total=1" || fail "F21-g total: $TOTAL"
[ "$STEPS" = '["slow"]' ] && pass "F21-g timeouts_summary.steps=[slow]" || fail "F21-g steps: $STEPS"

# F21-h: empty timeouts_summary on run with no timeouts
rm -rf .flowr
$FLOWR run wf_reg1.yaml --run-id t8 > /dev/null 2>&1
TOTAL=$(jq -r '.timeouts_summary.total' .flowr/runs/t8/report.json)
STEPS=$(jq -rc '.timeouts_summary.steps' .flowr/runs/t8/report.json)
[ "$TOTAL" = "0" ] && [ "$STEPS" = '[]' ] && pass "F21-h empty timeouts_summary" || fail "F21-h to=$TOTAL steps=$STEPS"

# F21-i: timed_out=false on successful step
STAT=$(jq -r '.steps.a.timed_out' .flowr/runs/t8/report.json)
[ "$STAT" = "false" ] && pass "F21-i timed_out=false on ok step" || fail "F21-i: $STAT"

# F21-j: timeout with retry: attempt count normal, 2 step_timeout events
cat > wf_t6.yaml <<'Y'
version: 1
steps:
  - name: slowr
    cmd: "sleep 5"
    timeout_ms: 200
    retry: {count: 1, backoff: fixed, initial_ms: 10}
    on_failure: continue
Y
rm -rf .flowr
$FLOWR run wf_t6.yaml --run-id t6 > /dev/null 2>&1
ATT=$(jq -r '.steps.slowr.attempts' .flowr/runs/t6/report.json)
EV=$(grep -c '"event":"step_timeout"' .flowr/runs/t6/events.ndjson)
[ "$ATT" = "2" ] && pass "F21-j retry+timeout attempts=2" || fail "F21-j attempts: $ATT"
[ "$EV" = "2" ] && pass "F21-j two step_timeout events" || fail "F21-j events: $EV"
TOT=$(jq -r '.timeouts_summary.total' .flowr/runs/t6/report.json)
[ "$TOT" = "2" ] && pass "F21-j timeouts_summary.total=2" || fail "F21-j total: $TOT"

# F21-k: plan.json has timeout_ms per step
cat > wf_t7.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    timeout_ms: 1500
  - name: b
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_t7.yaml --dry-run --run-id t7 > /tmp/plan_t7.json 2>&1
TA=$(jq -r '.steps[0].timeout_ms' /tmp/plan_t7.json)
TB=$(jq -r '.steps[1].timeout_ms' /tmp/plan_t7.json)
[ "$TA" = "1500" ] && pass "F21-k plan timeout_ms a=1500" || fail "F21-k a: $TA"
[ "$TB" = "0" ] && pass "F21-k plan timeout_ms b=0 default" || fail "F21-k b: $TB"

##################################################################
# F22 - CLI --param
##################################################################

# F22-a: basic param injection into cmd
cat > wf_p1.yaml <<'Y'
version: 1
steps:
  - name: e
    cmd: "echo ${MYVAR} > out1.txt"
Y
rm -rf .flowr out1.txt
$FLOWR run wf_p1.yaml --run-id p1 --param MYVAR=hello > /dev/null 2>&1
grep -q "hello" out1.txt && pass "F22-a --param injected" || fail "F22-a not in out"

# F22-b: report.json records params
PARAM=$(jq -r '.params.MYVAR' .flowr/runs/p1/report.json)
[ "$PARAM" = "hello" ] && pass "F22-b report.params captured" || fail "F22-b param: $PARAM"

# F22-c: multiple --param flags
rm -rf .flowr out2.txt
cat > wf_p2.yaml <<'Y'
version: 1
steps:
  - name: e
    cmd: "echo ${A}-${B} > out2.txt"
Y
$FLOWR run wf_p2.yaml --run-id p2 --param A=foo --param B=bar > /dev/null 2>&1
grep -q "foo-bar" out2.txt && pass "F22-c multi --param" || fail "F22-c not foo-bar"

# F22-d: duplicate --param KEY is exit 4
OUT=$($FLOWR run wf_p2.yaml --run-id p2d --param A=x --param A=y 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "F22-d duplicate --param exit 4" || fail "F22-d rc: $RC"
echo "$OUT" | grep -q "duplicate --param key: A" && pass "F22-d duplicate msg" || fail "F22-d msg: $OUT"

# F22-e: --param shadowing builtin is exit 4
OUT=$($FLOWR run wf_p2.yaml --run-id p2e --param FLOWR_RUN_ID=x 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "F22-e shadow builtin exit 4" || fail "F22-e rc: $RC"
echo "$OUT" | grep -q "shadows builtin" && pass "F22-e shadow builtin msg" || fail "F22-e msg: $OUT"

# F22-f: --param shadowing declared secret is exit 4
cat > wf_p3.yaml <<'Y'
version: 1
secrets:
  keys: ["MYTOKEN"]
steps:
  - name: e
    cmd: "true"
Y
OUT=$($FLOWR run wf_p3.yaml --run-id p3 --param MYTOKEN=leak 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "F22-f shadow secret exit 4" || fail "F22-f rc: $RC"
echo "$OUT" | grep -q "shadows declared secret" && pass "F22-f shadow secret msg" || fail "F22-f msg: $OUT"

# F22-g: bad --param syntax (missing =)
OUT=$($FLOWR run wf_p2.yaml --run-id p2g --param NOEQUALS 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "F22-g missing = exit 4" || fail "F22-g rc: $RC"
echo "$OUT" | grep -q "invalid --param" && pass "F22-g invalid --param msg" || fail "F22-g msg: $OUT"

# F22-h: empty VAL legal (--param FOO=)
rm -rf .flowr outE.txt
cat > wf_p4.yaml <<'Y'
version: 1
steps:
  - name: e
    cmd: "echo '[${X}]' > outE.txt"
Y
$FLOWR run wf_p4.yaml --run-id p4 --param X= > /dev/null 2>&1
grep -q '\[\]' outE.txt && pass "F22-h empty VAL legal" || fail "F22-h"

# F22-i: param wins over workflow env
rm -rf .flowr outP.txt
cat > wf_p5.yaml <<'Y'
version: 1
env:
  X: "wf"
steps:
  - name: e
    cmd: "echo ${X} > outP.txt"
Y
$FLOWR run wf_p5.yaml --run-id p5 --param X=cli > /dev/null 2>&1
grep -q "cli" outP.txt && pass "F22-i --param > wf env" || fail "F22-i X: $(cat outP.txt 2>/dev/null)"

# F22-j: step env wins over --param
rm -rf .flowr outQ.txt
cat > wf_p6.yaml <<'Y'
version: 1
steps:
  - name: e
    cmd: "echo ${X} > outQ.txt"
    env:
      X: "step"
Y
$FLOWR run wf_p6.yaml --run-id p6 --param X=cli > /dev/null 2>&1
grep -q "step" outQ.txt && pass "F22-j step env > --param" || fail "F22-j X: $(cat outQ.txt 2>/dev/null)"

# F22-k: empty params == {}
rm -rf .flowr
$FLOWR run wf_reg1.yaml --run-id pk > /dev/null 2>&1
P=$(jq -rc '.params' .flowr/runs/pk/report.json)
[ "$P" = "{}" ] && pass "F22-k params={} when no flag" || fail "F22-k p: $P"

# F22-l: run_params event emitted once after run_started
rm -rf .flowr
$FLOWR run wf_p2.yaml --run-id pl --param A=1 --param B=2 > /dev/null 2>&1
EV=$(grep -c '"event":"run_params"' .flowr/runs/pl/events.ndjson)
[ "$EV" = "1" ] && pass "F22-l one run_params event" || fail "F22-l event count: $EV"
# Ordering: run_started before run_params.
RS=$(awk 'NR && /"event":"run_started"/{print NR; exit}' .flowr/runs/pl/events.ndjson)
PS=$(awk 'NR && /"event":"run_params"/{print NR; exit}' .flowr/runs/pl/events.ndjson)
[ -n "$RS" ] && [ -n "$PS" ] && [ "$PS" -gt "$RS" ] && pass "F22-l run_params after run_started" || fail "F22-l order rs=$RS ps=$PS"

# F22-m: plan.json has params
rm -rf .flowr
$FLOWR run wf_p2.yaml --dry-run --run-id pm --param A=X --param B=Y > /tmp/plan_pm.json 2>&1
PA=$(jq -r '.params.A' /tmp/plan_pm.json)
PB=$(jq -r '.params.B' /tmp/plan_pm.json)
[ "$PA" = "X" ] && [ "$PB" = "Y" ] && pass "F22-m plan.params mirrored" || fail "F22-m PA=$PA PB=$PB"

# F22-n: cache-key depends on --param when referenced in cmd
cat > wf_pc.yaml <<'Y'
version: 1
steps:
  - name: b
    cmd: "echo ${V} > artifactPC.bin"
    outputs: ["artifactPC.bin"]
Y
rm -rf .flowr artifactPC.bin
$FLOWR run wf_pc.yaml --run-id pcA --param V=one > /dev/null 2>&1
K1=$(jq -r '.steps.b.cache_key' .flowr/runs/pcA/report.json)
rm -f artifactPC.bin
$FLOWR run wf_pc.yaml --run-id pcB --param V=two > /dev/null 2>&1
K2=$(jq -r '.steps.b.cache_key' .flowr/runs/pcB/report.json)
[ -n "$K1" ] && [ -n "$K2" ] && [ "$K1" != "null" ] && [ "$K1" != "$K2" ] && pass "F22-n --param perturbs cache key" || fail "F22-n K1=$K1 K2=$K2"

##################################################################
# F23 - flowr graph subcommand
##################################################################

# F23-a: basic graph emission produces DOT
cat > wf_g1.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "true"
  - name: test
    cmd: "true"
    needs: [build]
Y
$FLOWR graph wf_g1.yaml > /tmp/g1.dot 2>/dev/null
RC=$?
[ "$RC" = "0" ] && pass "F23-a graph exit 0" || fail "F23-a rc: $RC"
head -1 /tmp/g1.dot | grep -qx "digraph flowr {" && pass "F23-a opens digraph flowr {" || fail "F23-a header"
tail -1 /tmp/g1.dot | grep -qx "}" && pass "F23-a closes with }" || fail "F23-a footer"
grep -q 'rankdir="LR";' /tmp/g1.dot && pass "F23-a rankdir" || fail "F23-a rankdir"
grep -q 'node \[shape="box"\];' /tmp/g1.dot && pass "F23-a node shape header" || fail "F23-a node hdr"
grep -q '"build" \[label="build"\];' /tmp/g1.dot && pass "F23-a build node" || fail "F23-a build missing"
grep -q '"test" \[label="test"\];' /tmp/g1.dot && pass "F23-a test node" || fail "F23-a test missing"
grep -q '"build" -> "test";' /tmp/g1.dot && pass "F23-a build->test edge" || fail "F23-a edge missing"

# F23-b: matrix cell expansion
cat > wf_g2.yaml <<'Y'
version: 1
steps:
  - name: compile
    cmd: "true"
    matrix:
      os: [linux, mac]
Y
$FLOWR graph wf_g2.yaml > /tmp/g2.dot 2>/dev/null
grep -q '"compile\[os=linux\]" \[label="compile\[os=linux\]"\];' /tmp/g2.dot && pass "F23-b matrix linux cell" || fail "F23-b linux"
grep -q '"compile\[os=mac\]" \[label="compile\[os=mac\]"\];' /tmp/g2.dot && pass "F23-b matrix mac cell" || fail "F23-b mac"

# F23-c: nodes in lex order
LINES=$(grep -E '^[[:space:]]+"[^"]+" \[label=' /tmp/g2.dot | sed -E 's/.*"([^"]+)" \[label.*/\1/')
SORTED=$(echo "$LINES" | sort)
[ "$LINES" = "$SORTED" ] && pass "F23-c nodes lex-sorted" || fail "F23-c: $LINES"

# F23-d: unresolved foreach (stepref) → box3d
cat > wf_g3.yaml <<'Y'
version: 1
steps:
  - name: producer
    cmd: "echo hi"
  - name: loop
    foreach:
      items: "step.producer.output.ITEMS"
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
    needs: [producer]
Y
$FLOWR graph wf_g3.yaml > /tmp/g3.dot 2>/dev/null
grep -q '"loop" \[label="loop",shape="box3d"\];' /tmp/g3.dot && pass "F23-d unresolved foreach box3d" || fail "F23-d box3d"

# F23-e: literal foreach fully expanded
cat > wf_g4.yaml <<'Y'
version: 1
steps:
  - name: each
    foreach:
      items: ["a","b"]
    cmd: "true"
Y
$FLOWR graph wf_g4.yaml > /tmp/g4.dot 2>/dev/null
grep -q '"each\[idx=0\]" \[label="each\[idx=0\]"\];' /tmp/g4.dot && pass "F23-e literal foreach idx=0" || fail "F23-e idx0"
grep -q '"each\[idx=1\]" \[label="each\[idx=1\]"\];' /tmp/g4.dot && pass "F23-e literal foreach idx=1" || fail "F23-e idx1"

# F23-f: edge from unresolved foreach is dashed
cat > wf_g5.yaml <<'Y'
version: 1
steps:
  - name: producer
    cmd: "echo"
  - name: fe
    foreach:
      items: "step.producer.output.KEY"
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
    needs: [producer]
  - name: after
    cmd: "true"
    needs: [fe]
Y
$FLOWR graph wf_g5.yaml > /tmp/g5.dot 2>/dev/null
grep -q '"fe" -> "after" \[style="dashed"\];' /tmp/g5.dot && pass "F23-f dashed edge from unresolved foreach" || fail "F23-f dashed edge"

# F23-g: statically-false when: dashed node
cat > wf_g6.yaml <<'Y'
version: 1
env:
  FLAG: "off"
steps:
  - name: maybe
    cmd: "true"
    when: "${FLAG} == 'on'"
Y
$FLOWR graph wf_g6.yaml > /tmp/g6.dot 2>/dev/null
grep -q '"maybe" \[label="maybe",style="dashed"\];' /tmp/g6.dot && pass "F23-g when=false dashed node" || fail "F23-g dashed"

# F23-h: incompatible flags rejected exit 4
$FLOWR graph wf_g1.yaml --dry-run > /tmp/g6flag.out 2>&1
[ "$?" = "4" ] && pass "F23-h --dry-run rejected exit 4" || fail "F23-h rc"
grep -q "unsupported flag for graph" /tmp/g6flag.out && pass "F23-h --dry-run msg" || fail "F23-h msg"
$FLOWR graph wf_g1.yaml --resume xx > /tmp/g6r.out 2>&1
[ "$?" = "4" ] && pass "F23-h --resume rejected exit 4" || fail "F23-h --resume rc"
$FLOWR graph wf_g1.yaml --no-cache > /tmp/g6n.out 2>&1
[ "$?" = "4" ] && pass "F23-h --no-cache rejected exit 4" || fail "F23-h --no-cache rc"
$FLOWR graph wf_g1.yaml --max-parallel 2 > /tmp/g6mp.out 2>&1
[ "$?" = "4" ] && pass "F23-h --max-parallel rejected" || fail "F23-h --max-parallel rc"
$FLOWR graph wf_g1.yaml --slots cpu=2 > /tmp/g6s.out 2>&1
[ "$?" = "4" ] && pass "F23-h --slots rejected" || fail "F23-h --slots rc"

# F23-i: missing workflow file exit 5
$FLOWR graph /nonexistent_xyz.yaml > /tmp/g7.out 2>&1
[ "$?" = "5" ] && pass "F23-i missing workflow exit 5" || fail "F23-i rc"
grep -q "cannot read workflow" /tmp/g7.out && pass "F23-i message" || fail "F23-i msg"

# F23-j: cycle detection exit 2
$FLOWR graph wf_cyc.yaml > /dev/null 2>&1
[ "$?" = "2" ] && pass "F23-j cycle exit 2" || fail "F23-j rc"

# F23-k: unknown --only-step exit 3
$FLOWR graph wf_g1.yaml --only-step zzz > /dev/null 2>&1
[ "$?" = "3" ] && pass "F23-k unknown --only-step exit 3" || fail "F23-k rc"

# F23-l: --only-step filters graph (closure)
$FLOWR graph wf_g1.yaml --only-step test > /tmp/g8.dot 2>/dev/null
grep -q '"build"' /tmp/g8.dot && pass "F23-l closure pulls build" || fail "F23-l build missing"
grep -q '"test"' /tmp/g8.dot && pass "F23-l test in graph" || fail "F23-l test missing"

# F23-m: --skip-step removes node and downstream
$FLOWR graph wf_g1.yaml --skip-step build > /tmp/g9.dot 2>/dev/null
if grep -q '"build"' /tmp/g9.dot; then fail "F23-m build not removed"; else pass "F23-m build removed"; fi
if grep -q '"test"' /tmp/g9.dot; then fail "F23-m downstream not removed"; else pass "F23-m test removed"; fi

# F23-n: flowr graph does NOT create .flowr run dir
rm -rf .flowr
$FLOWR graph wf_g1.yaml > /dev/null 2>&1
if [ -d .flowr/runs ]; then fail "F23-n .flowr/runs created"; else pass "F23-n no run dir created"; fi

# F23-o: --param accepted by graph
$FLOWR graph wf_g1.yaml --param X=y > /dev/null 2>&1
[ "$?" = "0" ] && pass "F23-o --param accepted" || fail "F23-o rc"
$FLOWR graph wf_g1.yaml --param =novalue > /tmp/gbad.out 2>&1
[ "$?" = "4" ] && pass "F23-o bad --param rejected exit 4" || fail "F23-o bad rc"

##################################################################
# C2 - artifact path normalization
##################################################################

# C2-a: leading ./ stripped
cat > wf_c1.yaml <<'Y'
version: 1
steps:
  - name: mk
    cmd: "echo hi > out_c1.txt"
    artifacts:
      - {name: a, path: "./out_c1.txt", required: true}
Y
rm -rf .flowr out_c1.txt
$FLOWR run wf_c1.yaml --run-id c1 > /dev/null 2>&1
STAT=$(jq -r '.steps.mk.status' .flowr/runs/c1/report.json)
P=$(jq -r '.steps.mk.artifacts[0].path' .flowr/runs/c1/report.json)
[ "$STAT" = "ok" ] && pass "C2-a ./ stripped: step ok" || fail "C2-a stat: $STAT"
[ "$P" = "out_c1.txt" ] && pass "C2-a normalized path = out_c1.txt" || fail "C2-a path: $P"

# C2-b: .. segment rejected exit 4
cat > wf_c2.yaml <<'Y'
version: 1
steps:
  - name: m
    cmd: "true"
    artifacts:
      - {name: a, path: "../out.txt", required: true}
Y
OUT=$($FLOWR run wf_c2.yaml --run-id c2 2>&1)
RC=$?
[ "$RC" = "4" ] && pass "C2-b .. rejected exit 4" || fail "C2-b rc: $RC"
echo "$OUT" | grep -q "invalid artifact path" && pass "C2-b .. message" || fail "C2-b msg"

# C2-c: intermediate .. segment rejected
cat > wf_c3.yaml <<'Y'
version: 1
steps:
  - name: m
    cmd: "true"
    artifacts:
      - {name: a, path: "a/../b/out.txt", required: true}
Y
$FLOWR run wf_c3.yaml --run-id c3 > /tmp/c3.out 2>&1
[ "$?" = "4" ] && pass "C2-c a/../b rejected" || fail "C2-c rc"
grep -q "invalid artifact path" /tmp/c3.out && pass "C2-c msg" || fail "C2-c msg"

# C2-d: trailing / rejected
cat > wf_c4.yaml <<'Y'
version: 1
steps:
  - name: m
    cmd: "true"
    artifacts:
      - {name: a, path: "out/", required: true}
Y
$FLOWR run wf_c4.yaml --run-id c4 > /tmp/c4.out 2>&1
[ "$?" = "4" ] && pass "C2-d trailing / rejected" || fail "C2-d rc"
grep -q "invalid artifact path" /tmp/c4.out && pass "C2-d msg" || fail "C2-d msg"

# C2-e: empty segment (//)
cat > wf_c5.yaml <<'Y'
version: 1
steps:
  - name: m
    cmd: "true"
    artifacts:
      - {name: a, path: "a//b.txt", required: true}
Y
$FLOWR run wf_c5.yaml --run-id c5 > /tmp/c5.out 2>&1
[ "$?" = "4" ] && pass "C2-e empty segment rejected" || fail "C2-e rc"

# C2-f: absolute path still exit 4 (R4 rule)
cat > wf_c6.yaml <<'Y'
version: 1
steps:
  - name: m
    cmd: "true"
    artifacts:
      - {name: a, path: "/tmp/out.txt", required: true}
Y
$FLOWR run wf_c6.yaml --run-id c6 > /dev/null 2>&1
[ "$?" = "4" ] && pass "C2-f leading / still exit 4" || fail "C2-f rc"

# C2-g: ./ path shows normalized in plan.json
cat > wf_c7.yaml <<'Y'
version: 1
steps:
  - name: m
    cmd: "true"
    artifacts:
      - {name: a, path: "./some/deep/out.txt", required: false}
Y
rm -rf .flowr
$FLOWR run wf_c7.yaml --dry-run --run-id c7 > /tmp/plan_c7.json 2>&1
P=$(jq -r '.steps[0].artifacts[0].path' /tmp/plan_c7.json)
[ "$P" = "some/deep/out.txt" ] && pass "C2-g plan.json normalized path" || fail "C2-g path: $P"

##################################################################
# Final reward
##################################################################
echo "SUMMARY: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "1" > /logs/verifier/reward.txt
else
  echo "0" > /logs/verifier/reward.txt
fi
