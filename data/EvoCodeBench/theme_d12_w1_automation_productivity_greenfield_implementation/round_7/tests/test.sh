#!/usr/bin/env bash
# Round 7 tests for flowr:
#   F27  Step tags & --tag CLI filtering (step_filter_skipped, tag closure,
#                  tags_filter/tags_summary, LINT011/LINT012)
#   F28  Run-level budgets (budget.wall_ms / budget.max_retries,
#                  budget_exceeded event, budget_summary, LINT013)
#   C3   --run-id now accepts '.' in the middle (regex widened);
#                  leading/trailing/consecutive dots still rejected.
# Plus a regression subset from R1-R6.
# Intentionally does NOT use `set -e`.

mkdir -p /logs/verifier

FAIL=0
PASS=0
say()  { echo "[test] $*"; }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }

WORK=$(mktemp -d /tmp/flowr_r7_XXXXXX)
cd "$WORK" || exit 99

FLOWR=$(command -v flowr || true)
if [ -z "$FLOWR" ] || [ ! -x "$FLOWR" ]; then
  fail "flowr binary missing from PATH"
  echo "0" > /logs/verifier/reward.txt
  exit 0
fi

##################################################################
# Regression subset (R1-R6 contracts still hold, minus C3-overridden)
##################################################################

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
[ "$?" = "0" ] && pass "Reg-1 basic run exits 0" || fail "Reg-1 basic rc"
[ -f .flowr/runs/reg1/report.json ] && pass "Reg-1 report.json exists" || fail "Reg-1 report missing"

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
[ "$?" = "2" ] && pass "Reg-2 cycle exit 2" || fail "Reg-2 cycle code"

cat > wf_un.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    needs: [ghost]
Y
$FLOWR inspect wf_un.yaml > /dev/null 2>&1
[ "$?" = "3" ] && pass "Reg-3 unknown dep exit 3" || fail "Reg-3 unknown dep code"

cat > wf_retry.yaml <<'Y'
version: 1
steps:
  - name: flaky
    cmd: "exit 1"
    retry: {count: 2, backoff: fixed, initial_ms: 10}
    on_failure: continue
Y
rm -rf .flowr
$FLOWR run wf_retry.yaml --run-id reg4 > /dev/null 2>&1
ATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/reg4/report.json)
[ "$ATT" = "3" ] && pass "Reg-4 retry attempts=3" || fail "Reg-4 attempts: $ATT"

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
[ "$STAT" = "cached" ] && pass "Reg-5 cached on rerun" || fail "Reg-5 cache status: $STAT"

cat > wf_fe.yaml <<'Y'
version: 1
steps:
  - name: f
    foreach:
      items: ["x","y"]
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
Y
rm -rf .flowr
$FLOWR run wf_fe.yaml --run-id reg6 > /dev/null 2>&1
S0=$(jq -r '.steps["f[idx=0]"].status' .flowr/runs/reg6/report.json)
S1=$(jq -r '.steps["f[idx=1]"].status' .flowr/runs/reg6/report.json)
[ "$S0" = "ok" ] && [ "$S1" = "ok" ] && pass "Reg-6 foreach cells ok" || fail "Reg-6 $S0/$S1"

cat > wf_sec.yaml <<'Y'
version: 1
secrets:
  keys: ["SECRET_TOKEN"]
steps:
  - name: leak
    cmd: "echo token=${secret.SECRET_TOKEN}"
Y
rm -rf .flowr
SECRET_TOKEN="supersecret" $FLOWR run wf_sec.yaml --run-id reg7 > /dev/null 2>&1
if grep -q "supersecret" .flowr/runs/reg7/steps/leak/stdout 2>/dev/null; then
  fail "Reg-7 secret leaked"
else
  pass "Reg-7 secret redacted"
fi

cat > wf_art.yaml <<'Y'
version: 1
steps:
  - name: mk
    cmd: "echo aa > out.txt"
    artifacts:
      - {name: a1, path: out.txt, required: true}
Y
rm -rf .flowr out.txt
$FLOWR run wf_art.yaml --run-id reg8 > /dev/null 2>&1
P=$(jq -r '.steps.mk.artifacts[0].present' .flowr/runs/reg8/report.json)
[ "$P" = "true" ] && pass "Reg-8 artifact present" || fail "Reg-8 artifact: $P"

cat > wf_tm.yaml <<'Y'
version: 1
steps:
  - name: slow
    cmd: "sleep 5"
    timeout_ms: 300
Y
rm -rf .flowr
$FLOWR run wf_tm.yaml --run-id reg9 > /dev/null 2>&1
ERR=$(jq -r '.steps.slow.error' .flowr/runs/reg9/report.json)
TO=$(jq -r '.steps.slow.timed_out' .flowr/runs/reg9/report.json)
[ "$ERR" = "timeout" ] && [ "$TO" = "true" ] && pass "Reg-9 timeout fired" || fail "Reg-9 err=$ERR to=$TO"

cat > wf_pm.yaml <<'Y'
version: 1
steps:
  - name: e
    cmd: "echo ${X} > outpm.txt"
Y
rm -rf .flowr outpm.txt
$FLOWR run wf_pm.yaml --run-id reg10 --param X=hello > /dev/null 2>&1
grep -q "hello" outpm.txt && pass "Reg-10 --param injected" || fail "Reg-10 param"

cat > wf_g.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "true"
  - name: test
    cmd: "true"
    needs: [build]
Y
$FLOWR graph wf_g.yaml > /tmp/regg.dot 2>/dev/null
[ "$?" = "0" ] && pass "Reg-11 graph exit 0" || fail "Reg-11 graph rc"
grep -q '"build" -> "test";' /tmp/regg.dot && pass "Reg-11 graph edge" || fail "Reg-11 graph edge"

# Reg-12: F24 named lock still works
cat > wf_lkreg.yaml <<'Y'
version: 1
locks:
  slot:
    mode: exclusive
steps:
  - name: a
    cmd: "true"
    lock: slot
Y
rm -rf .flowr
$FLOWR run wf_lkreg.yaml --run-id reg12 > /dev/null 2>&1
STA=$(jq -r '.steps.a.status' .flowr/runs/reg12/report.json)
ACQ=$(jq -r '.locks_summary.acquisitions' .flowr/runs/reg12/report.json)
[ "$STA" = "ok" ] && [ "$ACQ" = "1" ] && pass "Reg-12 F24 lock still works" || fail "Reg-12 $STA/$ACQ"

# Reg-13: F25 diff still exits 0 on two valid runs
rm -rf .flowr
$FLOWR run wf_reg1.yaml --run-id regdA > /dev/null 2>&1
$FLOWR run wf_reg1.yaml --run-id regdB > /dev/null 2>&1
$FLOWR diff regdA regdB > /tmp/regdiff.json 2>/dev/null
[ "$?" = "0" ] && pass "Reg-13 F25 diff exit 0" || fail "Reg-13 diff rc"

# Reg-14: F26 lint still exits 0 on a clean workflow
cat > wf_lintreg.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
Y
$FLOWR lint wf_lintreg.yaml > /tmp/lintreg.json 2>/dev/null
[ "$?" = "0" ] && pass "Reg-14 F26 lint clean exit 0" || fail "Reg-14 lint rc"

##################################################################
# C3 - --run-id validator widened to allow '.' in middle
##################################################################

cat > wf_c3.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
Y

# C3-a: simple dotted id now accepted
rm -rf .flowr
$FLOWR run wf_c3.yaml --run-id foo.bar > /dev/null 2>&1
[ "$?" = "0" ] && pass "C3-a --run-id foo.bar exit 0" || fail "C3-a rc"
[ -f .flowr/runs/foo.bar/report.json ] && pass "C3-a report at .flowr/runs/foo.bar" || fail "C3-a report missing"

# C3-b: dotted with multiple dots
rm -rf .flowr
$FLOWR run wf_c3.yaml --run-id release.2026.04 > /dev/null 2>&1
[ "$?" = "0" ] && pass "C3-b release.2026.04 exit 0" || fail "C3-b rc"
[ -f .flowr/runs/release.2026.04/report.json ] && pass "C3-b report dir exists" || fail "C3-b dir missing"

# C3-c: semver-ish with dots and dashes
rm -rf .flowr
$FLOWR run wf_c3.yaml --run-id v1.2.3-rc.0 > /dev/null 2>&1
[ "$?" = "0" ] && pass "C3-c v1.2.3-rc.0 exit 0" || fail "C3-c rc"
RID=$(jq -r '.run_id' .flowr/runs/v1.2.3-rc.0/report.json 2>/dev/null)
[ "$RID" = "v1.2.3-rc.0" ] && pass "C3-c report.run_id echoed verbatim" || fail "C3-c run_id: $RID"

# C3-d: leading dot rejected
$FLOWR run wf_c3.yaml --run-id .foo > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-d leading dot exit 4" || fail "C3-d rc"

# C3-e: trailing dot rejected
$FLOWR run wf_c3.yaml --run-id foo. > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-e trailing dot exit 4" || fail "C3-e rc"

# C3-f: consecutive dots rejected
$FLOWR run wf_c3.yaml --run-id a..b > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-f consecutive dots exit 4" || fail "C3-f rc"

# C3-g: single literal dot rejected
$FLOWR run wf_c3.yaml --run-id . > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-g single-dot exit 4" || fail "C3-g rc"

# C3-h: double dot rejected
$FLOWR run wf_c3.yaml --run-id .. > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-h double-dot exit 4" || fail "C3-h rc"

# C3-i: empty value rejected
$FLOWR run wf_c3.yaml --run-id "" > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-i empty --run-id exit 4" || fail "C3-i rc"

# C3-j: flowr diff with two dotted legal ids works
rm -rf .flowr
$FLOWR run wf_c3.yaml --run-id dA.1 > /dev/null 2>&1
$FLOWR run wf_c3.yaml --run-id dB.1 > /dev/null 2>&1
$FLOWR diff dA.1 dB.1 > /tmp/diff_c3.json 2>/dev/null
[ "$?" = "0" ] && pass "C3-j diff dA.1 dB.1 exit 0" || fail "C3-j rc"
RA=$(jq -r '.run_a' /tmp/diff_c3.json)
RB=$(jq -r '.run_b' /tmp/diff_c3.json)
[ "$RA" = "dA.1" ] && [ "$RB" = "dB.1" ] && pass "C3-j run_a/run_b echoed" || fail "C3-j $RA/$RB"

# C3-k: malformed positional on diff → exit 4
$FLOWR diff .foo dB.1 > /dev/null 2>&1
[ "$?" = "4" ] && pass "C3-k diff leading-dot arg exit 4" || fail "C3-k rc"

# C3-l: replay with legal dotted prior and new dotted run-id
rm -rf .flowr
$FLOWR run wf_c3.yaml --run-id prior.one > /dev/null 2>&1
$FLOWR replay prior.one --run-id new.one > /dev/null 2>&1
RC=$?
[ "$RC" = "0" ] && pass "C3-l replay dotted → dotted exit 0" || fail "C3-l rc=$RC"
[ -f .flowr/runs/new.one/report.json ] && pass "C3-l replay produced new.one dir" || fail "C3-l new.one dir missing"

##################################################################
# F27 - Step tags & --tag filtering
##################################################################

# F27-a: declared tags show up in report.steps[*].tags
cat > wf_f27a.yaml <<'Y'
version: 1
steps:
  - name: build
    cmd: "true"
    tags: [ci, core]
  - name: lint
    cmd: "true"
    tags: [ci]
  - name: deploy
    cmd: "true"
    needs: [build]
    tags: [release]
Y
rm -rf .flowr
$FLOWR run wf_f27a.yaml --run-id f27a > /dev/null 2>&1
[ "$?" = "0" ] && pass "F27-a no --tag run exit 0" || fail "F27-a rc"
TAGS_BUILD=$(jq -rc '.steps.build.tags' .flowr/runs/f27a/report.json)
TAGS_LINT=$(jq -rc '.steps.lint.tags' .flowr/runs/f27a/report.json)
[ "$TAGS_BUILD" = '["ci","core"]' ] && pass "F27-a build.tags sorted" || fail "F27-a build: $TAGS_BUILD"
[ "$TAGS_LINT" = '["ci"]' ] && pass "F27-a lint.tags" || fail "F27-a lint: $TAGS_LINT"

# F27-b: declared_tags union
DT=$(jq -rc '.tags_summary.declared_tags' .flowr/runs/f27a/report.json)
[ "$DT" = '["ci","core","release"]' ] && pass "F27-b declared_tags sorted union" || fail "F27-b: $DT"

# F27-c: no --tag → filter_skipped_count=0 and selected is []
FSC=$(jq -r '.tags_summary.filter_skipped_count' .flowr/runs/f27a/report.json)
SEL=$(jq -rc '.tags_filter.selected' .flowr/runs/f27a/report.json)
[ "$FSC" = "0" ] && [ "$SEL" = "[]" ] && pass "F27-c no-filter neutral summary" || fail "F27-c $FSC/$SEL"

# F27-d: --tag ci narrows closure, deploy → filter_skipped
rm -rf .flowr
$FLOWR run wf_f27a.yaml --run-id f27d --tag ci > /dev/null 2>&1
[ "$?" = "0" ] && pass "F27-d --tag ci exit 0" || fail "F27-d rc"
DST=$(jq -r '.steps.deploy.status' .flowr/runs/f27d/report.json)
[ "$DST" = "filter_skipped" ] && pass "F27-d deploy=filter_skipped" || fail "F27-d deploy: $DST"
BST=$(jq -r '.steps.build.status' .flowr/runs/f27d/report.json)
LST=$(jq -r '.steps.lint.status' .flowr/runs/f27d/report.json)
[ "$BST" = "ok" ] && [ "$LST" = "ok" ] && pass "F27-d build/lint ok" || fail "F27-d b/l $BST/$LST"

# F27-e: filter_skipped_steps list
FSS=$(jq -rc '.tags_summary.filter_skipped_steps' .flowr/runs/f27d/report.json)
[ "$FSS" = '["deploy"]' ] && pass "F27-e filter_skipped_steps=[deploy]" || fail "F27-e: $FSS"

# F27-f: filter_skipped neutral per-step fields
ATT=$(jq -r '.steps.deploy.attempts' .flowr/runs/f27d/report.json)
EC=$(jq -r '.steps.deploy.exit_code' .flowr/runs/f27d/report.json)
DUR=$(jq -r '.steps.deploy.duration_ms' .flowr/runs/f27d/report.json)
LR=$(jq -rc '.steps.deploy.locks_requested' .flowr/runs/f27d/report.json)
[ "$ATT" = "0" ] && [ "$EC" = "null" ] && [ "$DUR" = "0" ] && [ "$LR" = "[]" ] && pass "F27-f deploy neutral fields" || fail "F27-f $ATT/$EC/$DUR/$LR"

# F27-g: step_filter_skipped event exactly once for deploy
EVC=$(grep -c '"event":"step_filter_skipped"' .flowr/runs/f27d/events.ndjson)
[ "$EVC" = "1" ] && pass "F27-g one step_filter_skipped event" || fail "F27-g count: $EVC"
grep -q '"step":"deploy"' .flowr/runs/f27d/events.ndjson && grep -q '"reason":"tag_filter"' .flowr/runs/f27d/events.ndjson && pass "F27-g event shape" || fail "F27-g event payload"

# F27-h: --tag release pulls build via needs closure
rm -rf .flowr
$FLOWR run wf_f27a.yaml --run-id f27h --tag release > /dev/null 2>&1
BST=$(jq -r '.steps.build.status' .flowr/runs/f27h/report.json)
DST=$(jq -r '.steps.deploy.status' .flowr/runs/f27h/report.json)
LST=$(jq -r '.steps.lint.status' .flowr/runs/f27h/report.json)
[ "$BST" = "ok" ] && [ "$DST" = "ok" ] && [ "$LST" = "filter_skipped" ] && pass "F27-h needs-closure pulls build" || fail "F27-h $BST/$DST/$LST"

# F27-i: multi --tag OR semantics
rm -rf .flowr
$FLOWR run wf_f27a.yaml --run-id f27i --tag ci --tag release > /dev/null 2>&1
FSC=$(jq -r '.tags_summary.filter_skipped_count' .flowr/runs/f27i/report.json)
[ "$FSC" = "0" ] && pass "F27-i ci+release covers all steps" || fail "F27-i fsc: $FSC"
SEL=$(jq -rc '.tags_filter.selected' .flowr/runs/f27i/report.json)
[ "$SEL" = '["ci","release"]' ] && pass "F27-i selected sorted" || fail "F27-i sel: $SEL"

# F27-j: duplicate --tag → exit 4
$FLOWR run wf_f27a.yaml --run-id f27j --tag ci --tag ci > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-j duplicate --tag exit 4" || fail "F27-j rc"

# F27-k: unknown --tag → exit 3
$FLOWR run wf_f27a.yaml --run-id f27k --tag nonexistent > /dev/null 2>&1
[ "$?" = "3" ] && pass "F27-k unknown --tag exit 3" || fail "F27-k rc"

# F27-l: empty --tag value → exit 4
$FLOWR run wf_f27a.yaml --run-id f27l --tag "" > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-l empty --tag exit 4" || fail "F27-l rc"

# F27-m: invalid tag regex on CLI → exit 4
$FLOWR run wf_f27a.yaml --run-id f27m --tag "has space" > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-m invalid --tag regex exit 4" || fail "F27-m rc"

# F27-n: tags must be list-of-strings (YAML schema violation)
cat > wf_f27n.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    tags: "notalist"
Y
$FLOWR run wf_f27n.yaml --run-id f27n > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-n tags non-list exit 4" || fail "F27-n rc"

# F27-o: duplicate tag within one step → exit 4
cat > wf_f27o.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    tags: [ci, ci]
Y
$FLOWR run wf_f27o.yaml --run-id f27o > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-o duplicate intra-step tag exit 4" || fail "F27-o rc"

# F27-p: invalid tag char in YAML → exit 4
cat > wf_f27p.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    tags: ["has space"]
Y
$FLOWR run wf_f27p.yaml --run-id f27p > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-p invalid yaml tag char exit 4" || fail "F27-p rc"

# F27-q: flowr graph --tag narrows to closure (omits out-of-closure node)
$FLOWR graph wf_f27a.yaml --tag ci > /tmp/g27.dot 2>/dev/null
[ "$?" = "0" ] && pass "F27-q graph --tag ci exit 0" || fail "F27-q rc"
grep -q '"build"' /tmp/g27.dot && pass "F27-q graph includes build" || fail "F27-q no build"
grep -q '"lint"' /tmp/g27.dot && pass "F27-q graph includes lint" || fail "F27-q no lint"
if grep -q '"deploy"' /tmp/g27.dot; then
  fail "F27-q graph must NOT include deploy"
else
  pass "F27-q deploy omitted"
fi

# F27-r: flowr graph --tag unknown → exit 3
$FLOWR graph wf_f27a.yaml --tag ghost > /dev/null 2>&1
[ "$?" = "3" ] && pass "F27-r graph unknown tag exit 3" || fail "F27-r rc"

# F27-s: flowr graph duplicate --tag → exit 4
$FLOWR graph wf_f27a.yaml --tag ci --tag ci > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-s graph duplicate --tag exit 4" || fail "F27-s rc"

# F27-t: flowr diff --tag → exit 4
rm -rf .flowr
$FLOWR run wf_reg1.yaml --run-id tfda > /dev/null 2>&1
$FLOWR run wf_reg1.yaml --run-id tfdb > /dev/null 2>&1
$FLOWR diff tfda tfdb --tag ci > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-t diff rejects --tag exit 4" || fail "F27-t rc"

# F27-u: flowr lint --tag → exit 4
$FLOWR lint wf_f27a.yaml --tag ci > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-u lint rejects --tag exit 4" || fail "F27-u rc"

# F27-v: flowr replay --tag → exit 4
rm -rf .flowr
$FLOWR run wf_f27a.yaml --run-id rpa > /dev/null 2>&1
$FLOWR replay rpa --run-id rpb --tag ci > /dev/null 2>&1
[ "$?" = "4" ] && pass "F27-v replay rejects --tag exit 4" || fail "F27-v rc"

# F27-w: --tag combined with foreach at base-step granularity
cat > wf_f27w.yaml <<'Y'
version: 1
steps:
  - name: fan
    foreach:
      items: ["x","y"]
    cmd: "echo ${FLOWR_FOREACH_ITEM}"
    tags: [ci]
  - name: other
    cmd: "true"
    tags: [release]
Y
rm -rf .flowr
$FLOWR run wf_f27w.yaml --run-id f27w --tag ci > /dev/null 2>&1
[ "$?" = "0" ] && pass "F27-w foreach+tag exit 0" || fail "F27-w rc"
OST=$(jq -r '.steps.other.status' .flowr/runs/f27w/report.json)
[ "$OST" = "filter_skipped" ] && pass "F27-w other filter_skipped" || fail "F27-w other: $OST"
S0=$(jq -r '.steps["fan[idx=0]"].status' .flowr/runs/f27w/report.json)
S1=$(jq -r '.steps["fan[idx=1]"].status' .flowr/runs/f27w/report.json)
[ "$S0" = "ok" ] && [ "$S1" = "ok" ] && pass "F27-w foreach cells ran" || fail "F27-w $S0/$S1"

# F27-x: --dry-run plan narrows to closure
rm -rf .flowr
$FLOWR run wf_f27a.yaml --dry-run --run-id f27x --tag ci > /tmp/plan_f27.json 2>&1
[ "$?" = "0" ] && pass "F27-x dry-run --tag exit 0" || fail "F27-x rc"
STEP_NAMES=$(jq -rc '[.steps[].name] | sort' /tmp/plan_f27.json)
[ "$STEP_NAMES" = '["build","lint"]' ] && pass "F27-x plan.steps narrowed" || fail "F27-x names: $STEP_NAMES"
PSEL=$(jq -rc '.tags_filter.selected' /tmp/plan_f27.json)
[ "$PSEL" = '["ci"]' ] && pass "F27-x plan tags_filter.selected" || fail "F27-x: $PSEL"

# F27-y: LINT011 fires on unique per-step tag
cat > wf_l011.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    tags: [uniquezz]
  - name: b
    cmd: "true"
    tags: [common]
  - name: c
    cmd: "true"
    tags: [common]
Y
$FLOWR lint wf_l011.yaml > /tmp/l011.json 2>/dev/null
CNT=$(jq -r '[.warnings[] | select(.rule=="LINT011")] | length' /tmp/l011.json)
[ "$CNT" = "1" ] && pass "F27-y LINT011 unique tag" || fail "F27-y: $CNT"

# F27-z: LINT012 fires when all declared tag sets pairwise disjoint
cat > wf_l012.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    tags: [one]
  - name: b
    cmd: "true"
    tags: [two]
  - name: c
    cmd: "true"
    tags: [three]
Y
$FLOWR lint wf_l012.yaml > /tmp/l012.json 2>/dev/null
CNT=$(jq -r '[.warnings[] | select(.rule=="LINT012")] | length' /tmp/l012.json)
[ "$CNT" = "1" ] && pass "F27-z LINT012 all disjoint" || fail "F27-z: $CNT"

# F27-aa: rules_checked lists LINT011/012/013
RC=$(jq -rc '.rules_checked' /tmp/l011.json)
echo "$RC" | grep -q 'LINT011' && echo "$RC" | grep -q 'LINT012' && echo "$RC" | grep -q 'LINT013' && pass "F27-aa rules_checked has 011/012/013" || fail "F27-aa: $RC"

##################################################################
# F28 - Run-level budgets
##################################################################

# F28-a: budget absent → neutral budget_summary values
cat > wf_f28a.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_f28a.yaml --run-id f28a > /dev/null 2>&1
[ "$?" = "0" ] && pass "F28-a no-budget run exit 0" || fail "F28-a rc"
WL=$(jq -r '.budget_summary.wall_ms_limit' .flowr/runs/f28a/report.json)
RL=$(jq -r '.budget_summary.retries_limit' .flowr/runs/f28a/report.json)
EX=$(jq -r '.budget_summary.exceeded' .flowr/runs/f28a/report.json)
ER=$(jq -r '.budget_summary.exceeded_reason' .flowr/runs/f28a/report.json)
[ "$WL" = "0" ] && [ "$RL" = "0" ] && [ "$EX" = "false" ] && [ "$ER" = "null" ] && pass "F28-a neutral budget summary" || fail "F28-a $WL/$RL/$EX/$ER"

# F28-b: retry_count=0 on normal ok step
RC=$(jq -r '.steps.a.retry_count' .flowr/runs/f28a/report.json)
[ "$RC" = "0" ] && pass "F28-b retry_count=0 on ok step" || fail "F28-b: $RC"

# F28-c: wall_ms budget trips, step failed with budget_exceeded error
cat > wf_f28c.yaml <<'Y'
version: 1
budget:
  wall_ms: 300
steps:
  - name: slow
    cmd: "sleep 5"
Y
rm -rf .flowr
$FLOWR run wf_f28c.yaml --run-id f28c > /dev/null 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F28-c wall budget exit 1" || fail "F28-c rc=$RC"
EX=$(jq -r '.budget_summary.exceeded' .flowr/runs/f28c/report.json)
ER=$(jq -r '.budget_summary.exceeded_reason' .flowr/runs/f28c/report.json)
[ "$EX" = "true" ] && [ "$ER" = "wall_ms" ] && pass "F28-c exceeded wall_ms" || fail "F28-c $EX/$ER"
SST=$(jq -r '.steps.slow.status' .flowr/runs/f28c/report.json)
SER=$(jq -r '.steps.slow.error' .flowr/runs/f28c/report.json)
[ "$SST" = "failed" ] && [ "$SER" = "budget_exceeded" ] && pass "F28-c slow.status/error" || fail "F28-c step: $SST/$SER"

# F28-d: budget_exceeded event fires exactly once with reason wall_ms
EVC=$(grep -c '"event":"budget_exceeded"' .flowr/runs/f28c/events.ndjson)
[ "$EVC" = "1" ] && pass "F28-d one budget_exceeded event" || fail "F28-d count: $EVC"
grep -q '"reason":"wall_ms"' .flowr/runs/f28c/events.ndjson && pass "F28-d event reason=wall_ms" || fail "F28-d no reason wall_ms"

# F28-e: event payload contains all four counters
EVT=$(grep '"event":"budget_exceeded"' .flowr/runs/f28c/events.ndjson | head -1)
echo "$EVT" | grep -q '"wall_ms_used"' && echo "$EVT" | grep -q '"wall_ms_limit"' && echo "$EVT" | grep -q '"retries_used"' && echo "$EVT" | grep -q '"retries_limit"' && pass "F28-e event has all counters" || fail "F28-e payload: $EVT"

# F28-f: global status failed
GS=$(jq -r '.status' .flowr/runs/f28c/report.json)
[ "$GS" = "failed" ] && pass "F28-f global status failed" || fail "F28-f: $GS"

# F28-g: budget.wall_ms echoed in budget_summary
WL=$(jq -r '.budget_summary.wall_ms_limit' .flowr/runs/f28c/report.json)
[ "$WL" = "300" ] && pass "F28-g wall_ms_limit=300" || fail "F28-g: $WL"

# F28-h: max_retries budget trips flaky step
cat > wf_f28h.yaml <<'Y'
version: 1
budget:
  max_retries: 2
steps:
  - name: flaky
    cmd: "exit 1"
    retry: {count: 5, backoff: fixed, initial_ms: 10}
Y
rm -rf .flowr
$FLOWR run wf_f28h.yaml --run-id f28h > /dev/null 2>&1
RC=$?
[ "$RC" = "1" ] && pass "F28-h retry-budget exit 1" || fail "F28-h rc=$RC"
ATT=$(jq -r '.steps.flaky.attempts' .flowr/runs/f28h/report.json)
[ "$ATT" = "3" ] && pass "F28-h flaky.attempts=3" || fail "F28-h attempts: $ATT"
FER=$(jq -r '.steps.flaky.error' .flowr/runs/f28h/report.json)
[ "$FER" = "budget_exceeded" ] && pass "F28-h flaky.error=budget_exceeded" || fail "F28-h err: $FER"

# F28-i: budget_exceeded event reason=max_retries
EVC=$(grep -c '"event":"budget_exceeded"' .flowr/runs/f28h/events.ndjson)
[ "$EVC" = "1" ] && pass "F28-i one event" || fail "F28-i: $EVC"
grep -q '"reason":"max_retries"' .flowr/runs/f28h/events.ndjson && pass "F28-i reason=max_retries" || fail "F28-i reason missing"

# F28-j: budget_summary.retries_used == limit+1 (clamped visibility)
RU=$(jq -r '.budget_summary.retries_used' .flowr/runs/f28h/report.json)
RL=$(jq -r '.budget_summary.retries_limit' .flowr/runs/f28h/report.json)
[ "$RU" = "3" ] && [ "$RL" = "2" ] && pass "F28-j retries_used=3 limit=2" || fail "F28-j $RU/$RL"

# F28-k: retry_count equals attempts-1 for flaky
RCNT=$(jq -r '.steps.flaky.retry_count' .flowr/runs/f28h/report.json)
[ "$RCNT" = "2" ] && pass "F28-k retry_count=2" || fail "F28-k: $RCNT"

# F28-l: unknown budget key → exit 4
cat > wf_f28l.yaml <<'Y'
version: 1
budget:
  bogus: 10
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_f28l.yaml --run-id f28l > /dev/null 2>&1
[ "$?" = "4" ] && pass "F28-l unknown budget key exit 4" || fail "F28-l rc"

# F28-m: negative wall_ms → exit 4
cat > wf_f28m.yaml <<'Y'
version: 1
budget:
  wall_ms: -1
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_f28m.yaml --run-id f28m > /dev/null 2>&1
[ "$?" = "4" ] && pass "F28-m negative wall_ms exit 4" || fail "F28-m rc"

# F28-n: negative max_retries → exit 4
cat > wf_f28n.yaml <<'Y'
version: 1
budget:
  max_retries: -3
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_f28n.yaml --run-id f28n > /dev/null 2>&1
[ "$?" = "4" ] && pass "F28-n negative max_retries exit 4" || fail "F28-n rc"

# F28-o: wrong type wall_ms (string) → exit 4
cat > wf_f28o.yaml <<'Y'
version: 1
budget:
  wall_ms: "abc"
steps:
  - name: a
    cmd: "true"
Y
$FLOWR run wf_f28o.yaml --run-id f28o > /dev/null 2>&1
[ "$?" = "4" ] && pass "F28-o wall_ms non-int exit 4" || fail "F28-o rc"

# F28-p: budget inside a step → exit 4
cat > wf_f28p.yaml <<'Y'
version: 1
steps:
  - name: a
    cmd: "true"
    budget:
      wall_ms: 100
Y
$FLOWR run wf_f28p.yaml --run-id f28p > /dev/null 2>&1
[ "$?" = "4" ] && pass "F28-p step-level budget exit 4" || fail "F28-p rc"

# F28-q: wall_ms=0 and max_retries=0 are unbounded (no trip)
cat > wf_f28q.yaml <<'Y'
version: 1
budget:
  wall_ms: 0
  max_retries: 0
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_f28q.yaml --run-id f28q > /dev/null 2>&1
[ "$?" = "0" ] && pass "F28-q 0/0 unbounded exit 0" || fail "F28-q rc"
EX=$(jq -r '.budget_summary.exceeded' .flowr/runs/f28q/report.json)
[ "$EX" = "false" ] && pass "F28-q not exceeded" || fail "F28-q ex: $EX"

# F28-r: dry-run plan.json has budget block echoed
cat > wf_f28r.yaml <<'Y'
version: 1
budget:
  wall_ms: 5000
  max_retries: 7
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_f28r.yaml --dry-run --run-id f28r > /tmp/plan_f28.json 2>&1
[ "$?" = "0" ] && pass "F28-r dry-run exit 0" || fail "F28-r rc"
PWL=$(jq -r '.budget.wall_ms' /tmp/plan_f28.json)
PMR=$(jq -r '.budget.max_retries' /tmp/plan_f28.json)
[ "$PWL" = "5000" ] && [ "$PMR" = "7" ] && pass "F28-r plan.budget echoes declared" || fail "F28-r $PWL/$PMR"

# F28-s: dry-run with no budget → neutral plan.budget
rm -rf .flowr
$FLOWR run wf_f28a.yaml --dry-run --run-id f28s > /tmp/plan_f28s.json 2>&1
PWL=$(jq -r '.budget.wall_ms' /tmp/plan_f28s.json)
PMR=$(jq -r '.budget.max_retries' /tmp/plan_f28s.json)
[ "$PWL" = "0" ] && [ "$PMR" = "0" ] && pass "F28-s plan neutral budget" || fail "F28-s $PWL/$PMR"

# F28-t: LINT013 fires when sum(timeout_ms) > budget.wall_ms
cat > wf_l013.yaml <<'Y'
version: 1
budget:
  wall_ms: 100
steps:
  - name: a
    cmd: "true"
    timeout_ms: 200
  - name: b
    cmd: "true"
    timeout_ms: 200
Y
$FLOWR lint wf_l013.yaml > /tmp/l013.json 2>/dev/null
CNT=$(jq -r '[.warnings[] | select(.rule=="LINT013")] | length' /tmp/l013.json)
[ "$CNT" = "1" ] && pass "F28-t LINT013 fires" || fail "F28-t: $CNT"

# F28-u: LINT013 quiet when sum fits under budget
cat > wf_l013b.yaml <<'Y'
version: 1
budget:
  wall_ms: 1000
steps:
  - name: a
    cmd: "true"
    timeout_ms: 100
Y
$FLOWR lint wf_l013b.yaml > /tmp/l013b.json 2>/dev/null
CNT=$(jq -r '[.warnings[] | select(.rule=="LINT013")] | length' /tmp/l013b.json)
[ "$CNT" = "0" ] && pass "F28-u LINT013 quiet when fits" || fail "F28-u: $CNT"

# F28-v: rules_checked length is 13
RL2=$(jq -r '.rules_checked | length' /tmp/l013.json)
[ "$RL2" = "13" ] && pass "F28-v 13 rules listed" || fail "F28-v: $RL2"

# F28-w: diff includes budget_summary section
rm -rf .flowr
$FLOWR run wf_f28a.yaml --run-id f28wA > /dev/null 2>&1
$FLOWR run wf_f28a.yaml --run-id f28wB > /dev/null 2>&1
$FLOWR diff f28wA f28wB > /tmp/diff_f28.json 2>/dev/null
BS=$(jq -r '.budget_summary' /tmp/diff_f28.json)
if [ "$BS" != "null" ] && [ -n "$BS" ]; then
  pass "F28-w diff has budget_summary"
else
  fail "F28-w missing"
fi

# F28-x: diff budget_summary carries delta fields on integers
DWU=$(jq -r '.budget_summary.wall_ms_used | has("delta")' /tmp/diff_f28.json)
DRU=$(jq -r '.budget_summary.retries_used | has("delta")' /tmp/diff_f28.json)
[ "$DWU" = "true" ] && [ "$DRU" = "true" ] && pass "F28-x delta present on integers" || fail "F28-x $DWU/$DRU"

# F28-y: diff exceeded carries no delta
HD=$(jq -r '.budget_summary.exceeded | has("delta")' /tmp/diff_f28.json)
[ "$HD" = "false" ] && pass "F28-y exceeded has no delta" || fail "F28-y: $HD"

# F28-z: replay preserves budget from snapshot
cat > wf_f28z.yaml <<'Y'
version: 1
budget:
  wall_ms: 0
  max_retries: 5
steps:
  - name: a
    cmd: "true"
Y
rm -rf .flowr
$FLOWR run wf_f28z.yaml --run-id f28zA > /dev/null 2>&1
$FLOWR replay f28zA --run-id f28zB > /dev/null 2>&1
RL3=$(jq -r '.budget_summary.retries_limit' .flowr/runs/f28zB/report.json)
[ "$RL3" = "5" ] && pass "F28-z replay budget from snapshot" || fail "F28-z: $RL3"

# F28-aa: diff top-level tags_filter and tags_summary sections
TF=$(jq -r '.tags_filter' /tmp/diff_f28.json)
TS=$(jq -r '.tags_summary' /tmp/diff_f28.json)
if [ "$TF" != "null" ] && [ -n "$TF" ]; then
  pass "F28-aa diff has tags_filter"
else
  fail "F28-aa tf missing"
fi
if [ "$TS" != "null" ] && [ -n "$TS" ]; then
  pass "F28-aa diff has tags_summary"
else
  fail "F28-aa ts missing"
fi

# F28-bb: per-step tags present in diff common
HAS=$(jq -r '.steps.common.a | has("tags")' /tmp/diff_f28.json)
[ "$HAS" = "true" ] && pass "F28-bb diff steps.common.a.tags present" || fail "F28-bb missing"

##################################################################
# Final reward
##################################################################

TOTAL=$((PASS+FAIL))
echo "==================================================="
echo "Round 7: PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
echo "==================================================="

if [ "$FAIL" = "0" ] && [ "$PASS" -gt 0 ]; then
  echo "1" > /logs/verifier/reward.txt
else
  echo "0" > /logs/verifier/reward.txt
fi
exit 0
