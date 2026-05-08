#!/bin/bash
# Round 6 tests for jobforge schedule subcommand.

PASS=0
FAIL=0
FAILED_CASES=()

record_pass() { PASS=$((PASS+1)); echo "[PASS] $1"; }
record_fail() { FAIL=$((FAIL+1)); FAILED_CASES+=("$1"); echo "[FAIL] $1: $2"; }

if [ ! -x /usr/local/bin/jobforge ] && [ -d /app/cmd/jobforge ]; then
    (cd /app && go build -o /usr/local/bin/jobforge ./cmd/jobforge) 2>/tmp/build.err || true
fi
if [ ! -x /usr/local/bin/jobforge ]; then
    record_fail "binary_present" "no binary"
else
    record_pass "binary_present"
fi

SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT

# ---------- empty ----------
cat >"$SCRATCH/empty.json" <<'JSON'
{"jobs":[]}
JSON
got=$(jobforge schedule --spec "$SCRATCH/empty.json" --workers 2 2>/tmp/err)
if [ "$got" = "makespan=0" ]; then
    record_pass "schedule_empty_text"
else
    record_fail "schedule_empty_text" "got=<<<$got>>>"
fi
got=$(jobforge schedule --spec "$SCRATCH/empty.json" --workers 2 --format json 2>/tmp/err)
if [ "$got" = '{"workers":2,"makespan":0,"assignments":[]}' ]; then
    record_pass "schedule_empty_json"
else
    record_fail "schedule_empty_json" "got=<<<$got>>>"
fi

# ---------- chain ----------
cat >"$SCRATCH/chain.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["b"]}
]}
JSON
# N=2, chain should still be serial on worker 0
got=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 2 2>/tmp/err)
expected=$(printf 'makespan=3\na\tworker=0\tstart=0\tend=1\nb\tworker=0\tstart=1\tend=2\nc\tworker=0\tstart=2\tend=3')
if [ "$got" = "$expected" ]; then
    record_pass "schedule_chain_N2_text"
else
    record_fail "schedule_chain_N2_text" "got=<<<$got>>>"
fi

got=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 2 --format json 2>/tmp/err)
expected='{"workers":2,"makespan":3,"assignments":[{"name":"a","worker":0,"start":0,"end":1},{"name":"b","worker":0,"start":1,"end":2},{"name":"c","worker":0,"start":2,"end":3}]}'
if [ "$got" = "$expected" ]; then
    record_pass "schedule_chain_N2_json"
else
    record_fail "schedule_chain_N2_json" "got=<<<$got>>>"
fi

# ---------- fan-out ----------
cat >"$SCRATCH/fanout.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["a"]},
  {"name":"d","command":"true","deps":["b","c"]}
]}
JSON
got=$(jobforge schedule --spec "$SCRATCH/fanout.json" --workers 2 2>/tmp/err)
expected=$(printf 'makespan=3\na\tworker=0\tstart=0\tend=1\nb\tworker=0\tstart=1\tend=2\nc\tworker=1\tstart=1\tend=2\nd\tworker=0\tstart=2\tend=3')
if [ "$got" = "$expected" ]; then
    record_pass "schedule_fanout_N2"
else
    record_fail "schedule_fanout_N2" "got=<<<$got>>>"
fi

got=$(jobforge schedule --spec "$SCRATCH/fanout.json" --workers 1 2>/tmp/err)
expected=$(printf 'makespan=4\na\tworker=0\tstart=0\tend=1\nb\tworker=0\tstart=1\tend=2\nc\tworker=0\tstart=2\tend=3\nd\tworker=0\tstart=3\tend=4')
if [ "$got" = "$expected" ]; then
    record_pass "schedule_fanout_N1"
else
    record_fail "schedule_fanout_N1" "got=<<<$got>>>"
fi

got=$(jobforge schedule --spec "$SCRATCH/fanout.json" --workers 3 2>/tmp/err)
expected=$(printf 'makespan=3\na\tworker=0\tstart=0\tend=1\nb\tworker=0\tstart=1\tend=2\nc\tworker=1\tstart=1\tend=2\nd\tworker=0\tstart=2\tend=3')
if [ "$got" = "$expected" ]; then
    record_pass "schedule_fanout_N3_spare"
else
    record_fail "schedule_fanout_N3_spare" "got=<<<$got>>>"
fi

# ---------- 5 independent jobs, N=2: round-robin start, tie-break index ----------
cat >"$SCRATCH/indep5.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true"},
  {"name":"c","command":"true"},
  {"name":"d","command":"true"},
  {"name":"e","command":"true"}
]}
JSON
got=$(jobforge schedule --spec "$SCRATCH/indep5.json" --workers 2 2>/tmp/err)
expected=$(printf 'makespan=3\na\tworker=0\tstart=0\tend=1\nb\tworker=1\tstart=0\tend=1\nc\tworker=0\tstart=1\tend=2\nd\tworker=1\tstart=1\tend=2\ne\tworker=0\tstart=2\tend=3')
if [ "$got" = "$expected" ]; then
    record_pass "schedule_indep5_N2"
else
    record_fail "schedule_indep5_N2" "got=<<<$got>>>"
fi

# ---------- exact-bytes / newline ----------
bytes=$(jobforge schedule --spec "$SCRATCH/empty.json" --workers 1 2>/dev/null | wc -c)
# makespan=0\n = 11 bytes
if [ "$bytes" = "11" ]; then
    record_pass "schedule_empty_text_bytes"
else
    record_fail "schedule_empty_text_bytes" "bytes=$bytes"
fi

# JSON ends with exactly one newline
hex_tail=$(jobforge schedule --spec "$SCRATCH/empty.json" --workers 1 --format json 2>/dev/null | tail -c 2 | od -An -tx1 | tr -d ' \n')
if [ "$hex_tail" = "7d0a" ]; then
    # '}' then '\n'
    record_pass "schedule_json_trailing_newline"
else
    record_fail "schedule_json_trailing_newline" "hex=$hex_tail"
fi

# ---------- errors ----------
out=$(jobforge schedule --workers 1 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "schedule_missing_spec"
else
    record_fail "schedule_missing_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge schedule --spec "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: --workers required" ]; then
    record_pass "schedule_missing_workers"
else
    record_fail "schedule_missing_workers" "code=$code err=<<<$err>>>"
fi

for w in "0" "-1" "abc" "+1" "01" " 2" "2 " ""; do
    out=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers "$w" 2>/tmp/err)
    code=$?
    err=$(cat /tmp/err)
    if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --workers" ]; then
        record_pass "schedule_bad_workers_$(echo "$w" | od -An -tx1 | tr -d ' \n')"
    else
        # "" triggers missing_workers path; allow that.
        if [ -z "$w" ] && [ "$code" = "2" ] && [ -n "$err" ]; then
            record_pass "schedule_bad_workers_empty"
        else
            record_fail "schedule_bad_workers_$(echo "$w" | od -An -tx1 | tr -d ' \n')" "code=$code err=<<<$err>>>"
        fi
    fi
done

out=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 1 --format xml 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "schedule_bad_format"
else
    record_fail "schedule_bad_format" "code=$code err=<<<$err>>>"
fi

# cycle propagates validation
cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge schedule --spec "$SCRATCH/cycle.json" --workers 2 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "schedule_cycle"
else
    record_fail "schedule_cycle" "code=$code err=<<<$err>>>"
fi

# reject --only
out=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 2 --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "schedule_rejects_only"
else
    record_fail "schedule_rejects_only" "code=$code err=<<<$err>>>"
fi

# reject positional
out=$(jobforge schedule extra --spec "$SCRATCH/chain.json" --workers 2 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "schedule_rejects_positional"
else
    record_fail "schedule_rejects_positional" "code=$code err=<<<$err>>>"
fi

# ---------- regression sample ----------
got=$(jobforge hash --spec "$SCRATCH/chain.json" 2>/tmp/err)
if [ ${#got} = 12 ]; then
    record_pass "regression_hash_short_12"
else
    record_fail "regression_hash_short_12" "len=${#got}"
fi

got=$(jobforge diff --old "$SCRATCH/chain.json" --new "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$got" ]; then
    record_pass "regression_diff_equiv"
else
    record_fail "regression_diff_equiv" "code=$code out=<<<$got>>>"
fi

TOTAL=$((PASS+FAIL))
echo "----"
echo "Results: $PASS passed, $FAIL failed (total $TOTAL)"
if [ "$FAIL" -gt 0 ]; then
    for c in "${FAILED_CASES[@]}"; do echo "  - $c"; done
fi

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ] && [ "$TOTAL" -gt 0 ]; then
    echo "1" >/logs/verifier/reward.txt
else
    echo "0" >/logs/verifier/reward.txt
fi
exit 0
