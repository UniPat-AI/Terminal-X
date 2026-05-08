#!/usr/bin/env bash
# Round 1 tests for flowr.
# Accumulates PASS/FAIL and writes the final reward file.
# Intentionally does NOT use `set -e`.

mkdir -p /logs/verifier

FAIL=0
PASS=0
say() { echo "[test] $*"; }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }

WORK=$(mktemp -d /tmp/flowr_r1_XXXXXX)
cd "$WORK" || exit 99

# 0. Binary must exist on PATH and run from any working directory.
FLOWR=$(command -v flowr || true)
if [ -z "$FLOWR" ] || [ ! -x "$FLOWR" ]; then
  fail "flowr binary missing from PATH"
  echo "0" > /logs/verifier/reward.txt
  exit 0
fi

RFC='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$'

# ---- Case 1: basic serial pipeline ----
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
if $FLOWR run wf1.yaml --run-id r1 >/tmp/r1.out 2>&1; then
  pass "basic run exited 0"
else
  fail "basic run nonzero exit"
fi
if [ -f .flowr/runs/r1/report.json ]; then
  pass "report.json created"
  STATUS=$(jq -r .status .flowr/runs/r1/report.json)
  [ "$STATUS" = "ok" ] && pass "global status ok" || fail "global status: $STATUS"
  ASTAT=$(jq -r '.steps.a.status' .flowr/runs/r1/report.json)
  [ "$ASTAT" = "ok" ] && pass "a.status ok" || fail "a.status: $ASTAT"
  BSTAT=$(jq -r '.steps.b.status' .flowr/runs/r1/report.json)
  [ "$BSTAT" = "ok" ] && pass "b.status ok" || fail "b.status: $BSTAT"
  ORDER=$(jq -rc '.order_attempted' .flowr/runs/r1/report.json)
  [ "$ORDER" = '["a","b"]' ] && pass "order_attempted sequential" || fail "order_attempted: $ORDER"
  [ -f .flowr/runs/r1/steps/a/stdout ] && pass "a stdout exists" || fail "a stdout missing"
  [ -f .flowr/runs/r1/steps/b/meta.json ] && pass "b meta.json exists" || fail "b meta.json missing"
  TS_RUN=$(jq -r .started_at .flowr/runs/r1/report.json)
  echo "$TS_RUN" | grep -Eq "$RFC" && pass "run started_at RFC3339 ms UTC" || fail "run started_at fmt: $TS_RUN"
else
  fail "report.json not created"
fi
[ -f a.out ] && pass "a.out side-effect file present" || fail "a.out missing"

# ---- Case 2: inspect layered order ----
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
  - name: d
    cmd: "true"
    needs: [b, c]
Y
if $FLOWR inspect wf2.yaml > /tmp/insp2.json 2>&1; then
  pass "inspect clean graph exit 0"
  ORD=$(jq -rc .order /tmp/insp2.json)
  [ "$ORD" = '[["a"],["b","c"],["d"]]' ] && pass "layered order" || fail "layered order: $ORD"
else
  fail "inspect exited nonzero on clean graph"
fi

# ---- Case 3: cycle detection ----
cat > wf3.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [c]
  - name: b
    cmd: "true"
    needs: [a]
  - name: c
    cmd: "true"
    needs: [b]
Y
$FLOWR inspect wf3.yaml > /tmp/insp3.json
CODE=$?
[ "$CODE" = "2" ] && pass "cycle exit 2" || fail "cycle exit: $CODE"
$FLOWR run wf3.yaml --run-id r3 > /tmp/r3.out 2>&1
CODE=$?
[ "$CODE" = "2" ] && pass "run cyclic exits 2" || fail "run cyclic: $CODE"

# ---- Case 4: unknown dep ----
cat > wf4.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [ghost]
Y
$FLOWR inspect wf4.yaml > /tmp/insp4.json
CODE=$?
[ "$CODE" = "3" ] && pass "unknown dep exit 3" || fail "unknown dep exit: $CODE"
$FLOWR run wf4.yaml --run-id r4 > /tmp/r4.out 2>&1
CODE=$?
[ "$CODE" = "3" ] && pass "run unknown-dep exits 3" || fail "run unknown-dep: $CODE"

# ---- Case 5: parallel execution ----
cat > wf5.yaml <<'Y'
version: 1
steps:
  - name: s1
    cmd: "sleep 1"
  - name: s2
    cmd: "sleep 1"
  - name: s3
    cmd: "sleep 1"
  - name: s4
    cmd: "sleep 1"
Y
rm -rf .flowr
T0=$(date +%s%3N)
$FLOWR run wf5.yaml --max-parallel 4 --run-id r5 > /tmp/r5.out 2>&1
RC=$?
T1=$(date +%s%3N)
ELAPSED=$((T1-T0))
[ "$RC" = "0" ] && pass "parallel run ok" || fail "parallel run rc: $RC"
if [ "$ELAPSED" -lt 3900 ]; then
  pass "parallel elapsed ${ELAPSED}ms < 3900ms"
else
  fail "parallel elapsed ${ELAPSED}ms >= 3900ms"
fi

# ---- Case 6: max-parallel respected ----
rm -rf .flowr
T0=$(date +%s%3N)
$FLOWR run wf5.yaml --max-parallel 2 --run-id r6 > /tmp/r6.out 2>&1
RC=$?
T1=$(date +%s%3N)
ELAPSED=$((T1-T0))
[ "$RC" = "0" ] && pass "max-parallel=2 ok" || fail "max-par=2 rc: $RC"
if [ "$ELAPSED" -ge 1800 ] && [ "$ELAPSED" -lt 6000 ]; then
  pass "max-parallel=2 elapsed in [1800,6000)"
else
  fail "max-parallel=2 elapsed outside [1800,6000): ${ELAPSED}ms"
fi

# ---- Case 7: halt on failure cancels rest ----
cat > wf7.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "exit 3"
  - name: after
    cmd: "echo should-not-run"
    needs: [bad]
  - name: parallel_good
    cmd: "sleep 0.2; echo ok"
Y
rm -rf .flowr
$FLOWR run wf7.yaml --max-parallel 4 --run-id r7 > /tmp/r7.out 2>&1
RC=$?
[ "$RC" = "1" ] && pass "halt overall exit 1" || fail "halt overall rc: $RC"
GSTAT=$(jq -r .status .flowr/runs/r7/report.json)
[ "$GSTAT" = "failed" ] && pass "halt global failed" || fail "halt global: $GSTAT"
ASTAT=$(jq -r '.steps.after.status' .flowr/runs/r7/report.json)
[ "$ASTAT" = "cancelled" ] && pass "after cancelled" || fail "after: $ASTAT"
AEC=$(jq -r '.steps.after.exit_code' .flowr/runs/r7/report.json)
[ "$AEC" = "null" ] && pass "cancelled exit_code null" || fail "cancelled exit_code: $AEC"
ADUR=$(jq -r '.steps.after.duration_ms' .flowr/runs/r7/report.json)
[ "$ADUR" = "0" ] && pass "cancelled duration_ms 0" || fail "cancelled duration_ms: $ADUR"
[ ! -f .flowr/runs/r7/steps/after/stdout ] && pass "cancelled step no stdout file" || fail "cancelled step has stdout"

# ---- Case 8: on_failure continue ----
cat > wf8.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "exit 5"
    on_failure: continue
  - name: child
    cmd: "echo should-be-skipped"
    needs: [bad]
  - name: sibling
    cmd: "echo sib"
Y
rm -rf .flowr
$FLOWR run wf8.yaml --run-id r8 > /tmp/r8.out 2>&1
RC=$?
GSTAT=$(jq -r .status .flowr/runs/r8/report.json)
[ "$GSTAT" = "failed" ] && pass "continue global failed" || fail "continue global: $GSTAT"
CHSTAT=$(jq -r '.steps.child.status' .flowr/runs/r8/report.json)
[ "$CHSTAT" = "skipped" ] && pass "child skipped" || fail "child: $CHSTAT"
SIBSTAT=$(jq -r '.steps.sibling.status' .flowr/runs/r8/report.json)
[ "$SIBSTAT" = "ok" ] && pass "sibling ok" || fail "sibling: $SIBSTAT"
[ "$RC" = "1" ] && pass "continue exit 1" || fail "continue rc: $RC"

# ---- Case 9: retries succeed eventually ----
cat > wf9.yaml <<'Y'
version: 1
steps:
  - name: flaky
    cmd: "f=/tmp/flaky_counter_r1; c=$$(cat $$f 2>/dev/null || echo 0); c=$$((c+1)); echo $$c > $$f; test $$c -ge 3"
    retries: 3
Y
rm -f /tmp/flaky_counter_r1
rm -rf .flowr
$FLOWR run wf9.yaml --run-id r9 > /tmp/r9.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "retries succeed exit 0" || fail "retries rc: $RC"
FATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/r9/report.json)
[ "$FATT" = "3" ] && pass "flaky attempts=3" || fail "flaky attempts: $FATT"

# ---- Case 10: timeout ----
cat > wf10.yaml <<'Y'
version: 1
steps:
  - name: slow
    cmd: "sleep 5"
    timeout_ms: 500
Y
rm -rf .flowr
T0=$(date +%s%3N)
$FLOWR run wf10.yaml --run-id r10 > /tmp/r10.out 2>&1
RC=$?
T1=$(date +%s%3N)
ELAPSED=$((T1-T0))
[ "$RC" = "1" ] && pass "timeout exit 1" || fail "timeout rc: $RC"
if [ "$ELAPSED" -lt 4500 ]; then
  pass "timeout honored (${ELAPSED}ms)"
else
  fail "timeout not honored (${ELAPSED}ms)"
fi

# ---- Case 11: bad YAML and missing file ----
printf 'this is: : not: valid: yaml: [' > bad.yaml
$FLOWR inspect bad.yaml > /tmp/bad.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "bad yaml exit 4" || fail "bad yaml rc: $RC"
$FLOWR inspect /no/such/file.yaml > /tmp/miss.out 2>&1
RC=$?
[ "$RC" = "5" ] && pass "missing file exit 5" || fail "missing file rc: $RC"

# ---- Case 12: env merge ----
cat > wf12.yaml <<'Y'
version: 1
env:
  FOO: global
  BAR: keep
steps:
  - name: e
    cmd: "echo FOO=$FOO BAR=$BAR > env.out"
    env:
      FOO: step
Y
rm -rf .flowr env.out
$FLOWR run wf12.yaml --run-id r12 > /tmp/r12.out 2>&1
grep -q "FOO=step BAR=keep" env.out && pass "env merge step>global" || fail "env merge: $(cat env.out 2>/dev/null)"

# ---- Case 13: duplicate step ----
cat > wf13.yaml <<'Y'
version: 1
steps:
  - name: dup
    cmd: "true"
  - name: dup
    cmd: "true"
Y
$FLOWR inspect wf13.yaml > /tmp/dup.out 2>&1
RC=$?
[ "$RC" = "3" ] && pass "duplicate exit 3" || fail "duplicate rc: $RC"

# ---- Case 14: unknown step field ----
cat > wf14.yaml <<'Y'
version: 1
steps:
  - name: x
    cmd: "true"
    weird_key: 1
Y
$FLOWR inspect wf14.yaml > /tmp/uk.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "unknown key exit 4" || fail "unknown key rc: $RC"

# ---- Case 15: matrix expansion ----
cat > wf15.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo $FLOWR_MATRIX_os $FLOWR_MATRIX_arch"
    matrix:
      os: [linux, darwin]
      arch: [amd64, arm64]
Y
$FLOWR inspect wf15.yaml > /tmp/m.json 2>&1
RC=$?
[ "$RC" = "0" ] && pass "matrix inspect ok" || fail "matrix inspect rc: $RC"
STEPS=$(jq -rc .steps /tmp/m.json)
EXPECT='["build[arch=amd64,os=darwin]","build[arch=amd64,os=linux]","build[arch=arm64,os=darwin]","build[arch=arm64,os=linux]"]'
[ "$STEPS" = "$EXPECT" ] && pass "matrix expansion names lex ordered" || fail "matrix expansion: $STEPS"

rm -rf .flowr
$FLOWR run wf15.yaml --run-id r15 > /tmp/r15.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "matrix run ok" || fail "matrix run rc: $RC"
SCOUNT=$(jq -r '.steps | length' .flowr/runs/r15/report.json)
[ "$SCOUNT" = "4" ] && pass "4 matrix cells in report" || fail "matrix cells count: $SCOUNT"
# Each cell should have its env matrix vars applied.
OUT1=$(cat .flowr/runs/r15/steps/'build[arch=amd64,os=linux]'/stdout 2>/dev/null)
[ "$OUT1" = "linux amd64" ] && pass "matrix env vars applied linux/amd64" || fail "matrix env: '$OUT1'"
OUT2=$(cat .flowr/runs/r15/steps/'build[arch=arm64,os=darwin]'/stdout 2>/dev/null)
[ "$OUT2" = "darwin arm64" ] && pass "matrix env vars applied darwin/arm64" || fail "matrix env: '$OUT2'"

# ---- Case 16: matrix dependencies via base alias ----
cat > wf16.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "true"
    matrix:
      os: [linux, darwin]
  - name: package
    cmd: "echo done"
    needs: [build]
Y
rm -rf .flowr
$FLOWR run wf16.yaml --run-id r16 > /tmp/r16.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "matrix alias dep run ok" || fail "matrix alias run rc: $RC"
PKGSTAT=$(jq -r '.steps.package.status' .flowr/runs/r16/report.json)
[ "$PKGSTAT" = "ok" ] && pass "package runs after all matrix cells" || fail "package: $PKGSTAT"
# order_attempted: package must come AFTER all 2 build[...] cells.
ORD=$(jq -rc '.order_attempted' .flowr/runs/r16/report.json)
echo "$ORD" | jq -e '[index("build[os=darwin]"), index("build[os=linux]"), index("package")] | .[2] > .[0] and .[2] > .[1]' >/dev/null && pass "package scheduled after all build cells" || fail "order_attempted: $ORD"

# ---- Case 17: matrix specific cell dependency ----
cat > wf17.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "true"
    matrix:
      os: [linux, darwin]
  - name: pkg_linux
    cmd: "echo just-linux"
    needs: ["build[os=linux]"]
Y
rm -rf .flowr
$FLOWR run wf17.yaml --run-id r17 > /tmp/r17.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "matrix specific-cell dep ok" || fail "specific cell rc: $RC"
PSTAT=$(jq -r '.steps.pkg_linux.status' .flowr/runs/r17/report.json)
[ "$PSTAT" = "ok" ] && pass "pkg_linux ok" || fail "pkg_linux: $PSTAT"

# ---- Case 18: interpolation ${VAR} ----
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
$FLOWR run wf18.yaml --run-id r18 > /tmp/r18.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "interpolation run ok" || fail "interp rc: $RC"
V=$(cat interp.out 2>/dev/null)
[ "$V" = "hello-world" ] && pass "interp produced hello-world" || fail "interp got: $V"

# ---- Case 19: undefined variable -> exit 4 ----
cat > wf19.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "echo ${DOES_NOT_EXIST_XYZ}"
Y
rm -rf .flowr
$FLOWR run wf19.yaml --run-id r19 > /tmp/r19.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "undefined var exit 4" || fail "undefined var rc: $RC"
grep -q "undefined variable" /tmp/r19.out && pass "undefined var error message" || fail "no undefined-var message"

# ---- Case 20: $$ escape produces literal $ char (observed via printf of the dollar char) ----
cat > wf20.yaml <<'Y'
version: 1
steps:
  - name: esc
    cmd: "printf '%s' 'X$$Y' > esc.out"
Y
rm -rf .flowr esc.out
$FLOWR run wf20.yaml --run-id r20 > /tmp/r20.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "dollar-escape run ok" || fail "dollar-escape rc: $RC"
V=$(cat esc.out 2>/dev/null)
[ "$V" = 'X$Y' ] && pass "literal \$ preserved (\$\$ -> \$)" || fail "escape got: $V"

# ---- Case 21: events.ndjson exists and is well-formed ----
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
$FLOWR run wf21.yaml --run-id r21 > /tmp/r21.out 2>&1
EV=.flowr/runs/r21/events.ndjson
[ -f "$EV" ] && pass "events.ndjson exists" || fail "events.ndjson missing"
if [ -f "$EV" ]; then
  # Each line valid JSON
  BAD=$(awk 'NF' "$EV" | while read -r line; do echo "$line" | jq . >/dev/null 2>&1 || echo BAD; done | grep -c BAD)
  [ "$BAD" = "0" ] && pass "all events lines valid JSON" || fail "$BAD invalid JSON lines"
  FIRST=$(head -n1 "$EV" | jq -r .event)
  [ "$FIRST" = "run_started" ] && pass "first event run_started" || fail "first event: $FIRST"
  LAST=$(tail -n1 "$EV" | jq -r .event)
  [ "$LAST" = "run_finished" ] && pass "last event run_finished" || fail "last event: $LAST"
  STARTS=$(grep -c '"event":"step_started"' "$EV")
  FINS=$(grep -c '"event":"step_finished"' "$EV")
  [ "$STARTS" = "2" ] && pass "two step_started events" || fail "step_started count: $STARTS"
  [ "$FINS" = "2" ] && pass "two step_finished events" || fail "step_finished count: $FINS"
  # Status field in run_finished:
  LSTAT=$(tail -n1 "$EV" | jq -r .status)
  [ "$LSTAT" = "ok" ] && pass "run_finished status ok" || fail "run_finished status: $LSTAT"
fi

# ---- Case 22: events.ndjson timeout status ----
cat > wf22.yaml <<'Y'
version: 1
steps:
  - name: slow
    cmd: "sleep 5"
    timeout_ms: 300
Y
rm -rf .flowr
$FLOWR run wf22.yaml --run-id r22 > /tmp/r22.out 2>&1
EV=.flowr/runs/r22/events.ndjson
TO=$(grep '"event":"step_finished"' "$EV" 2>/dev/null | jq -r .status | head -n1)
[ "$TO" = "timeout" ] && pass "step_finished status=timeout" || fail "timeout status in events: $TO"

# ---- Case 23: --only-step closure ----
cat > wf23.yaml <<'Y'
version: 1
steps:
  - name: prep
    cmd: "echo prep > prep.out"
  - name: middle
    cmd: "cat prep.out > middle.out; echo mid >> middle.out"
    needs: [prep]
  - name: other
    cmd: "echo other > other.out"
  - name: final
    cmd: "cat middle.out > final.out"
    needs: [middle]
Y
rm -rf .flowr prep.out middle.out other.out final.out
$FLOWR run wf23.yaml --run-id r23 --only-step middle > /tmp/r23.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "--only-step run ok" || fail "--only-step rc: $RC"
PSTAT=$(jq -r '.steps.prep.status' .flowr/runs/r23/report.json)
MSTAT=$(jq -r '.steps.middle.status' .flowr/runs/r23/report.json)
OSTAT=$(jq -r '.steps.other.status' .flowr/runs/r23/report.json)
FSTAT=$(jq -r '.steps.final.status' .flowr/runs/r23/report.json)
[ "$PSTAT" = "ok" ] && pass "prep ran (transitive dep)" || fail "prep: $PSTAT"
[ "$MSTAT" = "ok" ] && pass "middle ran" || fail "middle: $MSTAT"
[ "$OSTAT" = "skipped" ] && pass "other skipped" || fail "other: $OSTAT"
[ "$FSTAT" = "skipped" ] && pass "final skipped" || fail "final: $FSTAT"

# ---- Case 24: --skip-step with dependents ----
rm -rf .flowr prep.out middle.out other.out final.out
$FLOWR run wf23.yaml --run-id r24 --skip-step middle > /tmp/r24.out 2>&1
RC=$?
MSTAT=$(jq -r '.steps.middle.status' .flowr/runs/r24/report.json 2>/dev/null)
[ "$MSTAT" = "skipped" ] && pass "--skip-step middle skipped" || fail "skip middle: $MSTAT"
FSTAT=$(jq -r '.steps.final.status' .flowr/runs/r24/report.json)
[ "$FSTAT" = "skipped" ] && pass "--skip-step dependent final skipped" || fail "skip final: $FSTAT"
PSTAT=$(jq -r '.steps.prep.status' .flowr/runs/r24/report.json)
[ "$PSTAT" = "ok" ] && pass "prep still ok with --skip-step middle" || fail "prep: $PSTAT"

# ---- Case 25: --only-step invalid name -> exit 3 ----
$FLOWR run wf23.yaml --run-id r25 --only-step ghost > /tmp/r25.out 2>&1
RC=$?
[ "$RC" = "3" ] && pass "--only-step unknown exit 3" || fail "only unknown rc: $RC"

# ---- Case 26: step name with '[' rejected ----
cat > wf26.yaml <<'Y'
version: 1
steps:
  - name: "bad[name]"
    cmd: "true"
Y
$FLOWR inspect wf26.yaml > /tmp/26.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "bracket step name exit 4" || fail "bracket step name rc: $RC"

# ---- Case 27: env key invalid -> exit 4 ----
cat > wf27.yaml <<'Y'
version: 1
steps:
  - name: x
    cmd: "true"
    env:
      "bad-name": "1"
Y
$FLOWR inspect wf27.yaml > /tmp/27.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "bad env key exit 4" || fail "bad env key rc: $RC"

# ---- Case 28: FLOWR_STEP and FLOWR_RUN_ID builtins ----
cat > wf28.yaml <<'Y'
version: 1
steps:
  - name: show
    cmd: "echo STEP=${FLOWR_STEP} RUN=${FLOWR_RUN_ID} > show.out"
Y
rm -rf .flowr show.out
$FLOWR run wf28.yaml --run-id custom-run > /tmp/r28.out 2>&1
V=$(cat show.out 2>/dev/null)
[ "$V" = "STEP=show RUN=custom-run" ] && pass "builtins FLOWR_STEP FLOWR_RUN_ID" || fail "builtins: $V"

# ---- Case 29: invalid interpolation syntax ----
cat > wf29.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "echo ${UNCLOSED"
Y
$FLOWR run wf29.yaml --run-id r29 > /tmp/r29.out 2>&1
RC=$?
[ "$RC" = "4" ] && pass "unclosed \${ exit 4" || fail "unclosed rc: $RC"

# ---- Case 30: matrix cell meta.json uses expanded name ----
cat > wf30.yaml <<'Y'
version: 1
steps:
  - name: t
    cmd: "true"
    matrix:
      k: [a, b]
Y
rm -rf .flowr
$FLOWR run wf30.yaml --run-id r30 > /tmp/r30.out 2>&1
[ -f ".flowr/runs/r30/steps/t[k=a]/meta.json" ] && pass "matrix cell meta.json path" || fail "matrix meta path missing"
MNAME=$(jq -r .name ".flowr/runs/r30/steps/t[k=a]/meta.json" 2>/dev/null)
[ "$MNAME" = "t[k=a]" ] && pass "meta.json name is expanded" || fail "meta name: $MNAME"

# ---- Case 31: events chronological ordering ----
EV=.flowr/runs/r30/events.ndjson
if [ -f "$EV" ]; then
  TSLIST=$(grep -o '"ts":"[^"]*"' "$EV" | sed 's/"ts":"//; s/"$//')
  SORTED=$(echo "$TSLIST" | sort)
  if [ "$TSLIST" = "$SORTED" ]; then
    pass "events.ndjson chronologically sorted"
  else
    fail "events not in chronological order"
  fi
fi

# ---- Case 32: exit 5 for missing workflow ----
$FLOWR run /no/such/file.yaml > /tmp/m5.out 2>&1
RC=$?
[ "$RC" = "5" ] && pass "run missing file exit 5" || fail "run missing file rc: $RC"

# ---- Final reward ----
echo "SUMMARY: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "1" > /logs/verifier/reward.txt
else
  echo "0" > /logs/verifier/reward.txt
fi
exit 0
