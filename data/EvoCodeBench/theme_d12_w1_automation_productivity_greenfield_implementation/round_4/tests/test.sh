#!/usr/bin/env bash
# Round 4 tests for flowr: secrets (F18), artifacts (F19), dry-run (F20),
# plus a regression subset from rounds 1, 2, 3 (including R3's F15 foreach,
# F16 structured outputs, F17 resume).
# Intentionally does NOT use `set -e`.

mkdir -p /logs/verifier

FAIL=0
PASS=0
say()  { echo "[test] $*"; }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }

WORK=$(mktemp -d /tmp/flowr_r4_XXXXXX)
cd "$WORK" || exit 99

FLOWR=$(command -v flowr || true)
if [ -z "$FLOWR" ] || [ ! -x "$FLOWR" ]; then
  fail "flowr binary missing from PATH"
  echo "0" > /logs/verifier/reward.txt
  exit 0
fi

##################################################################
# Regression subset (R1/R2/R3 contracts must still hold)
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

# Reg-5: retry attempts recorded (R3 F12)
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

# Reg-6: conditional when (R3 F13)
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
DO=$(jq -r '.steps.do_me.status' .flowr/runs/reg6/report.json)
[ "$SKP" = "conditionally_skipped" ] && pass "Reg-6 cond-skip status" || fail "Reg-6 skip: $SKP"
[ "$DO" = "ok" ] && pass "Reg-6 do_me ok" || fail "Reg-6 do: $DO"

# Reg-7: hooks on_success (R3 F14)
cat > wf_hook.yaml <<'Y'
version: 1
hooks:
  on_start:   "echo start > hook_start.log"
  on_success: "echo success > hook_ok.log"
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr hook_start.log hook_ok.log
$FLOWR run wf_hook.yaml --run-id reg7 > /dev/null 2>&1
[ -f hook_start.log ] && pass "Reg-7 on_start fired" || fail "Reg-7 on_start missing"
[ -f hook_ok.log ] && pass "Reg-7 on_success fired" || fail "Reg-7 on_success missing"
HOKS=$(jq -r '.hooks.on_start.executed' .flowr/runs/reg7/report.json)
[ "$HOKS" = "true" ] && pass "Reg-7 hooks.on_start.executed=true" || fail "Reg-7 hook executed: $HOKS"

# Reg-8: caching (R2)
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
ST=$(jq -r '.steps.build.status' .flowr/runs/regC2/report.json)
[ "$ST" = "cached" ] && pass "Reg-8 second run cached" || fail "Reg-8 second run status: $ST"

# Reg-9: R3 F15 foreach literal list expansion
cat > wf_fe.yaml <<'Y'
version: 1
steps:
  - name: each
    foreach: {items: ["alpha", "beta", "gamma"]}
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
Y
rm -rf .flowr
$FLOWR run wf_fe.yaml --run-id reg9 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "Reg-9 foreach run ok" || fail "Reg-9 rc: $RC"
LEN=$(jq -r '[.steps | keys[] | select(startswith("each["))] | length' .flowr/runs/reg9/report.json)
[ "$LEN" = "3" ] && pass "Reg-9 foreach expanded=3" || fail "Reg-9 expanded: $LEN"
grep -q '"event":"step_foreach_expanded"' .flowr/runs/reg9/events.ndjson && pass "Reg-9 foreach event" || fail "Reg-9 foreach event missing"

# Reg-10: R3 F16 structured outputs — producer writes output.json, consumer references
cat > wf_so.yaml <<'Y'
version: 1
steps:
  - name: produce
    cmd: "mkdir -p .flowr/runs/so1/steps/produce && echo '{\"greeting\":\"hello\"}' > .flowr/runs/so1/steps/produce/output.json"
  - name: consume
    cmd: "echo got=${step.produce.output.greeting}"
    needs: [produce]
Y
rm -rf .flowr
$FLOWR run wf_so.yaml --run-id so1 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "Reg-10 structured outputs run ok" || fail "Reg-10 rc: $RC"
OUT=$(cat .flowr/runs/so1/steps/consume/stdout 2>/dev/null)
case "$OUT" in
  *"got=hello"*) pass "Reg-10 step.output resolved" ;;
  *) fail "Reg-10 consumer output: $OUT" ;;
esac

# Reg-11: R3 F17 resume — rerun inherits prior ok step
cat > wf_res.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo A"
  - name: b
    cmd: "echo B"
    needs: [a]
Y
rm -rf .flowr
$FLOWR run wf_res.yaml --run-id res_base > /dev/null 2>&1
$FLOWR run --resume res_base --run-id res_new > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "Reg-11 resume exits 0" || fail "Reg-11 rc: $RC"
STA=$(jq -r '.steps.a.status' .flowr/runs/res_new/report.json)
[ "$STA" = "inherited" ] && pass "Reg-11 a inherited" || fail "Reg-11 a status: $STA"
RF=$(jq -r '.resumed_from' .flowr/runs/res_new/report.json)
[ "$RF" = "res_base" ] && pass "Reg-11 resumed_from" || fail "Reg-11 resumed_from: $RF"
grep -q '"event":"run_resumed"' .flowr/runs/res_new/events.ndjson && pass "Reg-11 run_resumed event" || fail "Reg-11 run_resumed missing"

##################################################################
# F18 - Secrets
##################################################################

# F18-a: declared secret, redacted in stdout/events/report
cat > wf_s1.yaml <<'Y'
version: 1
secrets:
  keys: [MY_SECRET]
steps:
  - name: use_secret
    cmd: "echo token=${secret.MY_SECRET}"
Y
rm -rf .flowr
MY_SECRET="supersecret123" $FLOWR run wf_s1.yaml --run-id s1 > /tmp/s1.out 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F18-a run ok with secret" || fail "F18-a rc: $RC"
STDO=$(cat .flowr/runs/s1/steps/use_secret/stdout)
case "$STDO" in
  *supersecret123*) fail "F18-a raw secret leaked in stdout: $STDO" ;;
  *'***'*) pass "F18-a stdout redacted" ;;
  *) fail "F18-a stdout not redacted: $STDO" ;;
esac
grep -q 'supersecret123' .flowr/runs/s1/events.ndjson && fail "F18-a secret in events.ndjson" || pass "F18-a events.ndjson redacted"
grep -q 'supersecret123' .flowr/runs/s1/report.json && fail "F18-a secret in report.json" || pass "F18-a report.json redacted"
DECL=$(jq -rc '.secrets.declared' .flowr/runs/s1/report.json)
[ "$DECL" = '["MY_SECRET"]' ] && pass "F18-a secrets.declared" || fail "F18-a declared: $DECL"
RA=$(jq -r '.secrets.redactions_applied' .flowr/runs/s1/report.json)
[ -n "$RA" ] && [ "$RA" -gt 0 ] && pass "F18-a redactions_applied>0 ($RA)" || fail "F18-a redactions_applied: $RA"

# F18-b: undefined secret reference is exit 4
cat > wf_s2.yaml <<'Y'
version: 1
steps:
  - name: bad
    cmd: "echo ${secret.NOT_DECLARED}"
Y
$FLOWR run wf_s2.yaml > /tmp/s2.err 2>&1
RC=$?
[ "$RC" = "4" ] && pass "F18-b undefined secret exit 4" || fail "F18-b rc: $RC"
grep -q 'undefined secret' /tmp/s2.err && pass "F18-b error msg" || fail "F18-b error msg: $(cat /tmp/s2.err)"

# F18-c: bare ${NAME} referring to a declared secret — parent env may match,
# but the secret value is always redacted on its way out to any sink.
cat > wf_s3.yaml <<'Y'
version: 1
secrets:
  keys: [TOKEN_X]
steps:
  - name: bare
    cmd: "echo bare=${TOKEN_X}"
Y
rm -rf .flowr
TOKEN_X="shouldNotUse" $FLOWR run wf_s3.yaml --run-id s3 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F18-c bare-form run ok" || fail "F18-c rc: $RC"
grep -q 'shouldNotUse' .flowr/runs/s3/steps/bare/stdout && \
  fail "F18-c bare value leaked (redaction missed)" || pass "F18-c bare value redacted via redaction sink"

# F18-d: invalid secret name exit 4
cat > wf_s4.yaml <<'Y'
version: 1
secrets:
  keys: [BAD-NAME]
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_s4.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F18-d invalid secret name exit 4" || fail "F18-d rc not 4"

# F18-e: duplicate secret keys exit 4
cat > wf_s5.yaml <<'Y'
version: 1
secrets:
  keys: [ONE, ONE]
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_s5.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F18-e duplicate keys exit 4" || fail "F18-e rc not 4"

# F18-f: empty-string secret is not redacted (no declared value)
cat > wf_s6.yaml <<'Y'
version: 1
secrets:
  keys: [EMPTY_TOK]
steps:
  - name: s
    cmd: "echo end"
Y
unset EMPTY_TOK
rm -rf .flowr
$FLOWR run wf_s6.yaml --run-id s6 > /dev/null 2>&1
RA=$(jq -r '.secrets.redactions_applied' .flowr/runs/s6/report.json)
[ "$RA" = "0" ] && pass "F18-f empty secret redactions=0" || fail "F18-f: $RA"

# F18-g: longest-first substring-safe replacement
cat > wf_s7.yaml <<'Y'
version: 1
secrets:
  keys: [A_TOK, LONG_TOK]
steps:
  - name: t
    cmd: "printf '%s / %s' ${secret.A_TOK} ${secret.LONG_TOK}"
Y
rm -rf .flowr
A_TOK="abc" LONG_TOK="abcdef" $FLOWR run wf_s7.yaml --run-id s7 > /dev/null 2>&1
OUT=$(cat .flowr/runs/s7/steps/t/stdout)
case "$OUT" in
  "*** / ***") pass "F18-g substring-safe redaction" ;;
  *) fail "F18-g redaction wrong: '$OUT'" ;;
esac

# F18-h: no secrets block => declared: [], redactions_applied: 0
cat > wf_s8.yaml <<'Y'
version: 1
steps:
  - name: x
    cmd: "echo hi"
Y
rm -rf .flowr
$FLOWR run wf_s8.yaml --run-id s8 > /dev/null 2>&1
DECL=$(jq -rc '.secrets.declared' .flowr/runs/s8/report.json)
RA=$(jq -r '.secrets.redactions_applied' .flowr/runs/s8/report.json)
[ "$DECL" = '[]' ] && pass "F18-h no secrets declared=[]" || fail "F18-h declared: $DECL"
[ "$RA" = "0" ] && pass "F18-h no secrets redactions=0" || fail "F18-h ra: $RA"

# F18-i: unknown key in secrets block exit 4
cat > wf_s9.yaml <<'Y'
version: 1
secrets:
  keys: [OK_KEY]
  extra: bad
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_s9.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F18-i unknown secrets key exit 4" || fail "F18-i rc"

# F18-j: cache key stability - secret value change doesn't invalidate cache
cat > wf_s10.yaml <<'Y'
version: 1
secrets:
  keys: [C_TOK]
steps:
  - name: build
    cmd: "echo ${secret.C_TOK} > out.bin"
    outputs: [out.bin]
Y
rm -rf .flowr out.bin
C_TOK="val1" $FLOWR run wf_s10.yaml --run-id sc1 > /dev/null 2>&1
C_TOK="val2" $FLOWR run wf_s10.yaml --run-id sc2 > /dev/null 2>&1
ST=$(jq -r '.steps.build.status' .flowr/runs/sc2/report.json)
[ "$ST" = "cached" ] && pass "F18-j cache stable across secret change" || fail "F18-j not cached (status=$ST)"

##################################################################
# F19 - Artifacts
##################################################################

# F19-a: basic collection
cat > wf_a1.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "mkdir -p out && echo hi > out/binary"
    artifacts:
      - {name: binary, path: out/binary, required: true}
Y
rm -rf .flowr out
$FLOWR run wf_a1.yaml --run-id a1 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F19-a run ok" || fail "F19-a rc: $RC"
[ -f .flowr/runs/a1/artifacts/build/binary ] && pass "F19-a artifact copied" || fail "F19-a artifact not copied"
PRES=$(jq -r '.steps.build.artifacts[0].present' .flowr/runs/a1/report.json)
SIZE=$(jq -r '.steps.build.artifacts[0].size' .flowr/runs/a1/report.json)
SHA=$(jq -r '.steps.build.artifacts[0].sha256' .flowr/runs/a1/report.json)
[ "$PRES" = "true" ] && pass "F19-a present=true" || fail "F19-a present: $PRES"
[ "$SIZE" = "3" ] && pass "F19-a size=3" || fail "F19-a size: $SIZE"
[ -n "$SHA" ] && [ "$SHA" != "null" ] && pass "F19-a sha256 set" || fail "F19-a sha256: $SHA"

# F19-b: step_artifact event emitted
grep -q '"event":"step_artifact"' .flowr/runs/a1/events.ndjson && pass "F19-b step_artifact event" || fail "F19-b no event"
grep -q '"name":"binary"' .flowr/runs/a1/events.ndjson && pass "F19-b event name" || fail "F19-b name missing"

# F19-c: missing required => failed+missing_artifact
cat > wf_a2.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo producing_nothing"
    artifacts:
      - {name: missing_bin, path: out/nope, required: true}
Y
rm -rf .flowr out
$FLOWR run wf_a2.yaml --run-id a2 > /dev/null 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F19-c failed run rc=1" || fail "F19-c rc: $RC"
ST=$(jq -r '.steps.build.status' .flowr/runs/a2/report.json)
ER=$(jq -r '.steps.build.error' .flowr/runs/a2/report.json)
[ "$ST" = "failed" ] && pass "F19-c status=failed" || fail "F19-c status: $ST"
[ "$ER" = "missing_artifact" ] && pass "F19-c error=missing_artifact" || fail "F19-c error: $ER"

# F19-d: missing optional => present=false, no failure
cat > wf_a3.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo hi"
    artifacts:
      - {name: opt_file, path: out/opt, required: false}
Y
rm -rf .flowr out
$FLOWR run wf_a3.yaml --run-id a3 > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F19-d optional missing rc=0" || fail "F19-d rc: $RC"
PRES=$(jq -r '.steps.build.artifacts[0].present' .flowr/runs/a3/report.json)
SIZE=$(jq -r '.steps.build.artifacts[0].size' .flowr/runs/a3/report.json)
SHA=$(jq -r '.steps.build.artifacts[0].sha256' .flowr/runs/a3/report.json)
[ "$PRES" = "false" ] && pass "F19-d optional present=false" || fail "F19-d: $PRES"
[ "$SIZE" = "0" ] && pass "F19-d size=0" || fail "F19-d size: $SIZE"
[ "$SHA" = "null" ] && pass "F19-d sha=null" || fail "F19-d sha: $SHA"
grep -q 'step_artifact' .flowr/runs/a3/events.ndjson && fail "F19-d spurious event" || pass "F19-d no event for missing optional"

# F19-e: artifacts_summary counts
cat > wf_a4.yaml <<'Y'
version: 1
steps:
  - name: s1
    cmd: "mkdir -p o && echo a > o/a && echo b > o/b"
    artifacts:
      - {name: aa, path: o/a, required: true}
      - {name: bb, path: o/b, required: false}
      - {name: cc, path: o/c, required: false}
Y
rm -rf .flowr o
$FLOWR run wf_a4.yaml --run-id a4 > /dev/null 2>&1
COL=$(jq -r '.artifacts_summary.collected' .flowr/runs/a4/report.json)
MO=$(jq -r '.artifacts_summary.missing_optional' .flowr/runs/a4/report.json)
MR=$(jq -r '.artifacts_summary.missing_required' .flowr/runs/a4/report.json)
[ "$COL" = "2" ] && pass "F19-e collected=2" || fail "F19-e collected: $COL"
[ "$MO" = "1" ] && pass "F19-e missing_optional=1" || fail "F19-e mo: $MO"
[ "$MR" = "0" ] && pass "F19-e missing_required=0" || fail "F19-e mr: $MR"

# F19-f: no artifacts anywhere => summary all zeros
cat > wf_a5.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "echo hi"
Y
rm -rf .flowr
$FLOWR run wf_a5.yaml --run-id a5 > /dev/null 2>&1
COL=$(jq -r '.artifacts_summary.collected' .flowr/runs/a5/report.json)
MO=$(jq -r '.artifacts_summary.missing_optional' .flowr/runs/a5/report.json)
MR=$(jq -r '.artifacts_summary.missing_required' .flowr/runs/a5/report.json)
[ "$COL" = "0" ] && [ "$MO" = "0" ] && [ "$MR" = "0" ] && pass "F19-f zeros" || fail "F19-f: $COL/$MO/$MR"

# F19-g: invalid artifact name => exit 4
cat > wf_a6.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    artifacts:
      - {name: "-bad", path: out/x, required: true}
Y
$FLOWR run wf_a6.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F19-g invalid name exit 4" || fail "F19-g rc"

# F19-h: absolute path => exit 4
cat > wf_a7.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    artifacts:
      - {name: x, path: /etc/passwd, required: true}
Y
$FLOWR run wf_a7.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F19-h absolute path exit 4" || fail "F19-h rc"

# F19-i: unknown artifact key => exit 4
cat > wf_a8.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    artifacts:
      - {name: x, path: out/x, required: true, extra: bad}
Y
$FLOWR run wf_a8.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F19-i unknown key exit 4" || fail "F19-i rc"

# F19-j: missing `required` key => exit 4
cat > wf_a9.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    artifacts:
      - {name: x, path: out/x}
Y
$FLOWR run wf_a9.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F19-j missing required exit 4" || fail "F19-j rc"

# F19-k: duplicate artifact name => exit 4
cat > wf_a10.yaml <<'Y'
version: 1
steps:
  - name: s
    cmd: "true"
    artifacts:
      - {name: x, path: out/a, required: true}
      - {name: x, path: out/b, required: true}
Y
$FLOWR run wf_a10.yaml > /dev/null 2>&1
[ "$?" = "4" ] && pass "F19-k duplicate artifact exit 4" || fail "F19-k rc"

# F19-l: cached step reports artifacts: []
cat > wf_ac.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "mkdir -p o && echo hi > o/f"
    outputs: [o/f]
    artifacts:
      - {name: f, path: o/f, required: true}
Y
rm -rf .flowr o
$FLOWR run wf_ac.yaml --run-id ac1 > /dev/null 2>&1
$FLOWR run wf_ac.yaml --run-id ac2 > /dev/null 2>&1
ST=$(jq -r '.steps.build.status' .flowr/runs/ac2/report.json)
ALEN=$(jq -r '.steps.build.artifacts | length' .flowr/runs/ac2/report.json)
[ "$ST" = "cached" ] && [ "$ALEN" = "0" ] && pass "F19-l cached step empty artifacts" || fail "F19-l: st=$ST len=$ALEN"

##################################################################
# F20 - flowr run --dry-run
##################################################################

# F20-a: dry-run prints plan, exits 0, creates only plan.json + snapshot
cat > wf_d1.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo hi"
  - name: b
    cmd: "echo there"
    needs: [a]
Y
rm -rf .flowr
$FLOWR run wf_d1.yaml --dry-run --run-id dr1 > /tmp/plan.json 2> /tmp/dr1.err
RC=$?
[ "$RC" = "0" ] && pass "F20-a dry-run exit 0" || fail "F20-a rc: $RC (err: $(cat /tmp/dr1.err))"
[ -f .flowr/runs/dr1/plan.json ] && pass "F20-a plan.json exists" || fail "F20-a plan.json missing"
[ -f .flowr/runs/dr1/workflow.yaml.snapshot ] && pass "F20-a snapshot exists" || fail "F20-a snapshot missing"
[ ! -f .flowr/runs/dr1/events.ndjson ] && pass "F20-a no events.ndjson" || fail "F20-a events should not exist"
[ ! -f .flowr/runs/dr1/report.json ] && pass "F20-a no report.json" || fail "F20-a report should not exist"
[ ! -d .flowr/runs/dr1/steps ] && pass "F20-a no steps/ dir" || fail "F20-a steps/ should not exist"
if diff -q /tmp/plan.json .flowr/runs/dr1/plan.json > /dev/null 2>&1; then
  pass "F20-a stdout == plan.json bytes"
else
  fail "F20-a stdout vs plan.json differ"
fi

# Plan schema checks
RUNID=$(jq -r '.run_id' /tmp/plan.json)
[ "$RUNID" = "dr1" ] && pass "F20-a plan.run_id" || fail "F20-a run_id: $RUNID"
MP=$(jq -r '.max_parallel' /tmp/plan.json)
[ "$MP" = "4" ] && pass "F20-a default max_parallel=4" || fail "F20-a mp: $MP"
LAY=$(jq -rc '.layers' /tmp/plan.json)
[ "$LAY" = '[["a"],["b"]]' ] && pass "F20-a layers" || fail "F20-a layers: $LAY"
N0=$(jq -r '.steps[0].name' /tmp/plan.json)
[ "$N0" = "a" ] && pass "F20-a steps[0].name" || fail "F20-a steps[0]: $N0"
CMD0=$(jq -r '.steps[0].cmd' /tmp/plan.json)
[ "$CMD0" = "echo hi" ] && pass "F20-a cmd interpolated" || fail "F20-a cmd: $CMD0"
PIPE0=$(jq -r '.steps[0].pipe' /tmp/plan.json)
[ "$PIPE0" = "null" ] && pass "F20-a pipe=null when cmd set" || fail "F20-a pipe: $PIPE0"
CAC0=$(jq -r '.steps[0].cacheable' /tmp/plan.json)
[ "$CAC0" = "false" ] && pass "F20-a cacheable=false default" || fail "F20-a cacheable: $CAC0"
CK0=$(jq -r '.steps[0].cache_key' /tmp/plan.json)
[ "$CK0" = "null" ] && pass "F20-a cache_key=null" || fail "F20-a ck: $CK0"
RP=$(jq -rc '.steps[0].retry_policy' /tmp/plan.json)
echo "$RP" | jq -e '.count==0 and .backoff=="fixed" and .initial_ms==100 and .max_ms==0 and .jitter==false' > /dev/null && pass "F20-a default retry_policy" || fail "F20-a retry_policy: $RP"

# F20-b: dry-run with cacheable step projects cache_hit
cat > wf_d2.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "echo hi > out.bin"
    outputs: [out.bin]
Y
rm -rf .flowr out.bin
$FLOWR run wf_d2.yaml --run-id dr2a > /dev/null 2>&1
$FLOWR run wf_d2.yaml --dry-run --run-id dr2b > /tmp/plan2.json 2>&1
CAC=$(jq -r '.steps[0].cacheable' /tmp/plan2.json)
HIT=$(jq -r '.steps[0].cache_hit_projected' /tmp/plan2.json)
[ "$CAC" = "true" ] && pass "F20-b cacheable=true" || fail "F20-b cacheable: $CAC"
[ "$HIT" = "true" ] && pass "F20-b cache_hit_projected=true" || fail "F20-b hit: $HIT"

# F20-c: --dry-run with --no-cache => cache_hit_projected always false
$FLOWR run wf_d2.yaml --dry-run --no-cache --run-id dr2c > /tmp/plan3.json 2>&1
HIT=$(jq -r '.steps[0].cache_hit_projected' /tmp/plan3.json)
[ "$HIT" = "false" ] && pass "F20-c --no-cache projects false" || fail "F20-c hit: $HIT"

# F20-d: --only-step narrows plan.steps and plan.layers
cat > wf_d4.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
  - name: b
    cmd: "true"
  - name: c
    cmd: "true"
    needs: [a, b]
Y
rm -rf .flowr
$FLOWR run wf_d4.yaml --dry-run --run-id dr4 --only-step c > /tmp/plan4.json 2>&1
RC=$?
[ "$RC" = "0" ] && pass "F20-d --only-step ok" || fail "F20-d rc: $RC"
LEN=$(jq -r '.steps | length' /tmp/plan4.json)
[ "$LEN" = "3" ] && pass "F20-d only closure includes deps" || fail "F20-d len: $LEN"
$FLOWR run wf_d4.yaml --dry-run --run-id dr4b --only-step b > /tmp/plan4b.json 2>&1
NAMES=$(jq -rc '[.steps[].name] | sort' /tmp/plan4b.json)
[ "$NAMES" = '["b"]' ] && pass "F20-d b alone narrows" || fail "F20-d narrow: $NAMES"
LAY=$(jq -rc '.layers' /tmp/plan4b.json)
[ "$LAY" = '[["b"]]' ] && pass "F20-d layers narrow" || fail "F20-d layers: $LAY"

# F20-e: dry-run of a cycle still exits 2
cat > wf_d5.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [b]
  - name: b
    cmd: "true"
    needs: [a]
Y
$FLOWR run wf_d5.yaml --dry-run > /dev/null 2>&1
[ "$?" = "2" ] && pass "F20-e cycle exit 2" || fail "F20-e rc"

# F20-f: dry-run validation error (bad secret ref) exits 4
cat > wf_d6.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "echo ${secret.NOPE}"
Y
$FLOWR run wf_d6.yaml --dry-run > /dev/null 2>&1
[ "$?" = "4" ] && pass "F20-f bad secret exits 4 in dry-run" || fail "F20-f rc"

# F20-g: hooks plan field
cat > wf_d7.yaml <<'Y'
version: 1
hooks:
  on_start: "echo start"
  on_failure: "echo fail"
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_d7.yaml --dry-run --run-id dr7 > /tmp/plan7.json 2>&1
OS=$(jq -r '.hooks.on_start.declared' /tmp/plan7.json)
OSC=$(jq -r '.hooks.on_start.cmd' /tmp/plan7.json)
OK=$(jq -r '.hooks.on_success.declared' /tmp/plan7.json)
OKC=$(jq -r '.hooks.on_success.cmd' /tmp/plan7.json)
[ "$OS" = "true" ] && pass "F20-g on_start.declared=true" || fail "F20-g os: $OS"
[ "$OSC" = "echo start" ] && pass "F20-g on_start.cmd" || fail "F20-g osc: $OSC"
[ "$OK" = "false" ] && [ "$OKC" = "null" ] && pass "F20-g on_success not declared" || fail "F20-g ok: $OK/$OKC"
[ ! -d .flowr/runs/dr7/hooks ] && pass "F20-g hooks dir absent" || fail "F20-g hooks dir present"

# F20-h: secrets.declared field
cat > wf_d8.yaml <<'Y'
version: 1
secrets:
  keys: [XTOK, ATOK]
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_d8.yaml --dry-run --run-id dr8 > /tmp/plan8.json 2>&1
DECL=$(jq -rc '.secrets.declared' /tmp/plan8.json)
[ "$DECL" = '["ATOK","XTOK"]' ] && pass "F20-h secrets.declared sorted" || fail "F20-h: $DECL"

# F20-i: dry-run prints secret value redacted in cmd field
cat > wf_d9.yaml <<'Y'
version: 1
secrets:
  keys: [DRT]
steps:
  - name: a
    cmd: "echo ${secret.DRT}"
Y
rm -rf .flowr
DRT="leakyMcValue" $FLOWR run wf_d9.yaml --dry-run --run-id dr9 > /tmp/plan9.json 2>&1
grep -q 'leakyMcValue' /tmp/plan9.json && fail "F20-i secret leaked in plan" || pass "F20-i plan redacted"
CMD0=$(jq -r '.steps[0].cmd' /tmp/plan9.json)
case "$CMD0" in
  *'***'*) pass "F20-i cmd shows ***" ;;
  *) fail "F20-i cmd: $CMD0" ;;
esac

# F20-j: artifacts echoed in plan
cat > wf_d10.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    artifacts:
      - {name: bin, path: out/bin, required: true}
      - {name: rep, path: out/rep.txt, required: false}
Y
rm -rf .flowr
$FLOWR run wf_d10.yaml --dry-run --run-id dr10 > /tmp/plan10.json 2>&1
AL=$(jq -r '.steps[0].artifacts | length' /tmp/plan10.json)
A0N=$(jq -r '.steps[0].artifacts[0].name' /tmp/plan10.json)
A0R=$(jq -r '.steps[0].artifacts[0].required' /tmp/plan10.json)
[ "$AL" = "2" ] && pass "F20-j artifacts count" || fail "F20-j len: $AL"
[ "$A0N" = "bin" ] && pass "F20-j artifact name" || fail "F20-j name: $A0N"
[ "$A0R" = "true" ] && pass "F20-j required=true" || fail "F20-j req: $A0R"

# F20-k: when / when_result in plan
cat > wf_d11.yaml <<'Y'
version: 1
env:
  E: "prod"
steps:
  - name: a
    cmd: "true"
    when: "${E} == 'prod'"
  - name: b
    cmd: "true"
    when: "${E} == 'dev'"
Y
rm -rf .flowr
$FLOWR run wf_d11.yaml --dry-run --run-id dr11 > /tmp/plan11.json 2>&1
AWR=$(jq -r '.steps[0].when_result' /tmp/plan11.json)
BWR=$(jq -r '.steps[1].when_result' /tmp/plan11.json)
[ "$AWR" = "true" ] && pass "F20-k when_result true" || fail "F20-k awr: $AWR"
[ "$BWR" = "false" ] && pass "F20-k when_result false" || fail "F20-k bwr: $BWR"

# F20-l: retry block normalised in plan
cat > wf_d12.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    retry: {count: 2, backoff: exponential, initial_ms: 200, max_ms: 3000, jitter: true}
Y
rm -rf .flowr
$FLOWR run wf_d12.yaml --dry-run --run-id dr12 > /tmp/plan12.json 2>&1
RP=$(jq -rc '.steps[0].retry_policy' /tmp/plan12.json)
echo "$RP" | jq -e '.count==2 and .backoff=="exponential" and .initial_ms==200 and .max_ms==3000 and .jitter==true' > /dev/null && \
  pass "F20-l retry block normalised" || fail "F20-l rp: $RP"

##################################################################
# Final reward
##################################################################
echo "SUMMARY: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  echo "1" > /logs/verifier/reward.txt
else
  echo "0" > /logs/verifier/reward.txt
fi
