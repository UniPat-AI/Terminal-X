#!/bin/bash
# Round 7 tests for jobforge critical subcommand.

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

cat >"$SCRATCH/empty.json" <<'JSON'
{"jobs":[]}
JSON
got=$(jobforge critical --spec "$SCRATCH/empty.json" 2>/tmp/err)
if [ "$got" = "length=0" ]; then
    record_pass "critical_empty_text"
else
    record_fail "critical_empty_text" "got=<<<$got>>>"
fi

got=$(jobforge critical --spec "$SCRATCH/empty.json" --format json 2>/tmp/err)
if [ "$got" = '{"length":0,"path":[]}' ]; then
    record_pass "critical_empty_json"
else
    record_fail "critical_empty_json" "got=<<<$got>>>"
fi

jobforge critical --spec "$SCRATCH/empty.json" >"$SCRATCH/empty.txt" 2>"$SCRATCH/empty.err"
empty_text=$(tr -d '\n' <"$SCRATCH/empty.txt")
empty_text_tail=$(tail -c 1 "$SCRATCH/empty.txt" | od -An -tx1 | tr -d ' \n')
empty_text_lines=$(wc -l <"$SCRATCH/empty.txt" | tr -d ' ')
empty_err_bytes=$(wc -c <"$SCRATCH/empty.err" | tr -d ' ')
if [ "$empty_text" = "length=0" ] && [ "$empty_text_tail" = "0a" ] && [ "$empty_text_lines" = "1" ] && [ "$empty_err_bytes" = "0" ]; then
    record_pass "critical_empty_text_exact"
else
    record_fail "critical_empty_text_exact" "text=<<<$empty_text>>> tail=$empty_text_tail lines=$empty_text_lines err_bytes=$empty_err_bytes"
fi

jobforge critical --spec "$SCRATCH/empty.json" --format json >"$SCRATCH/empty-json.out" 2>"$SCRATCH/empty-json.err"
empty_json=$(tr -d '\n' <"$SCRATCH/empty-json.out")
empty_json_tail=$(tail -c 1 "$SCRATCH/empty-json.out" | od -An -tx1 | tr -d ' \n')
empty_json_lines=$(wc -l <"$SCRATCH/empty-json.out" | tr -d ' ')
empty_json_err_bytes=$(wc -c <"$SCRATCH/empty-json.err" | tr -d ' ')
if [ "$empty_json" = '{"length":0,"path":[]}' ] && [ "$empty_json_tail" = "0a" ] && [ "$empty_json_lines" = "1" ] && [ "$empty_json_err_bytes" = "0" ]; then
    record_pass "critical_empty_json_exact"
else
    record_fail "critical_empty_json_exact" "json=<<<$empty_json>>> tail=$empty_json_tail lines=$empty_json_lines err_bytes=$empty_json_err_bytes"
fi

cat >"$SCRATCH/single.json" <<'JSON'
{"jobs":[{"name":"x","command":"true"}]}
JSON
got=$(jobforge critical --spec "$SCRATCH/single.json" 2>/tmp/err)
expected=$'length=1\nx'
if [ "$got" = "$expected" ]; then
    record_pass "critical_single_text"
else
    record_fail "critical_single_text" "got=<<<$got>>>"
fi

got=$(jobforge critical --spec "$SCRATCH/single.json" --format json 2>/tmp/err)
if [ "$got" = '{"length":1,"path":["x"]}' ]; then
    record_pass "critical_single_json"
else
    record_fail "critical_single_json" "got=<<<$got>>>"
fi

cat >"$SCRATCH/chain.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["b"]}
]}
JSON
got=$(jobforge critical --spec "$SCRATCH/chain.json" 2>/tmp/err)
expected=$'length=3\na\nb\nc'
if [ "$got" = "$expected" ]; then
    record_pass "critical_chain_text"
else
    record_fail "critical_chain_text" "got=<<<$got>>>"
fi

got=$(jobforge critical --spec "$SCRATCH/chain.json" --format json 2>/tmp/err)
if [ "$got" = '{"length":3,"path":["a","b","c"]}' ]; then
    record_pass "critical_chain_json"
else
    record_fail "critical_chain_json" "got=<<<$got>>>"
fi

# Fan-in: byte-order tie-break on dep names (b before c)
cat >"$SCRATCH/fanin.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"c","command":"true","deps":["a"]},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"d","command":"true","deps":["c","b"]}
]}
JSON
got=$(jobforge critical --spec "$SCRATCH/fanin.json" 2>/tmp/err)
expected=$'length=3\na\nb\nd'
if [ "$got" = "$expected" ]; then
    record_pass "critical_fanin_byteorder"
else
    record_fail "critical_fanin_byteorder" "got=<<<$got>>>"
fi

# Two sinks same length: pick byte-first (a_sink beats b_sink)
cat >"$SCRATCH/twosink.json" <<'JSON'
{"jobs":[
  {"name":"r","command":"true"},
  {"name":"b_sink","command":"true","deps":["r"]},
  {"name":"a_sink","command":"true","deps":["r"]}
]}
JSON
got=$(jobforge critical --spec "$SCRATCH/twosink.json" 2>/tmp/err)
expected=$'length=2\nr\na_sink'
if [ "$got" = "$expected" ]; then
    record_pass "critical_two_sinks_byteorder"
else
    record_fail "critical_two_sinks_byteorder" "got=<<<$got>>>"
fi

# Longer path wins, shorter dep rejected
cat >"$SCRATCH/mixed.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["b"]},
  {"name":"x","command":"true"},
  {"name":"sink","command":"true","deps":["c","x"]}
]}
JSON
got=$(jobforge critical --spec "$SCRATCH/mixed.json" 2>/tmp/err)
expected=$'length=4\na\nb\nc\nsink'
if [ "$got" = "$expected" ]; then
    record_pass "critical_longest_wins"
else
    record_fail "critical_longest_wins" "got=<<<$got>>>"
fi

# Text trailing newline
bytes=$(jobforge critical --spec "$SCRATCH/chain.json" 2>/dev/null | wc -c)
if [ "$bytes" = "15" ]; then
    record_pass "critical_text_bytes"
else
    record_fail "critical_text_bytes" "bytes=$bytes"
fi

# JSON trailing newline
hex_tail=$(jobforge critical --spec "$SCRATCH/chain.json" --format json 2>/dev/null | tail -c 2 | od -An -tx1 | tr -d ' \n')
if [ "$hex_tail" = "7d0a" ]; then
    record_pass "critical_json_trailing_newline"
else
    record_fail "critical_json_trailing_newline" "hex=$hex_tail"
fi

# Errors
out=$(jobforge critical 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "critical_missing_spec"
else
    record_fail "critical_missing_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge critical --spec "$SCRATCH/chain.json" --format xml 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "critical_bad_format"
else
    record_fail "critical_bad_format" "code=$code err=<<<$err>>>"
fi

out=$(jobforge critical --spec "$SCRATCH/chain.json" --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "critical_rejects_only"
else
    record_fail "critical_rejects_only" "code=$code err=<<<$err>>>"
fi

out=$(jobforge critical --spec "$SCRATCH/chain.json" --bogus 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "critical_rejects_unknown_flag"
else
    record_fail "critical_rejects_unknown_flag" "code=$code err=<<<$err>>>"
fi

out=$(jobforge critical --spec "$SCRATCH/chain.json" extra 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "critical_rejects_positional"
else
    record_fail "critical_rejects_positional" "code=$code err=<<<$err>>>"
fi

cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge critical --spec "$SCRATCH/cycle.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "critical_cycle"
else
    record_fail "critical_cycle" "code=$code err=<<<$err>>>"
fi

# Regressions
got=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 1 2>/tmp/err | head -1)
if [ "$got" = "makespan=3" ]; then
    record_pass "regression_schedule"
else
    record_fail "regression_schedule" "got=<<<$got>>>"
fi

got=$(jobforge diff --old "$SCRATCH/chain.json" --new "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$got" ]; then
    record_pass "regression_diff"
else
    record_fail "regression_diff" "code=$code out=<<<$got>>>"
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
