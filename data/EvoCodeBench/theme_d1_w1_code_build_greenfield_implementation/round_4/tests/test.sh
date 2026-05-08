#!/bin/bash
# Round 4 tests for jobforge: hash subcommand + dot attr-separator correction.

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

got=$(jobforge hash --spec "$SCRATCH/empty.json" 2>/tmp/err)
if [ "$got" = "e3b0c44298fc" ]; then
    record_pass "hash_empty_short"
else
    record_fail "hash_empty_short" "got=$got"
fi
if [ ! -s /tmp/err ]; then
    record_pass "hash_empty_short_silent_stderr"
else
    record_fail "hash_empty_short_silent_stderr" "stderr=<<<$(cat /tmp/err)>>>"
fi

got=$(jobforge hash --spec "$SCRATCH/empty.json" --format long 2>/tmp/err)
if [ "$got" = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" ]; then
    record_pass "hash_empty_long"
else
    record_fail "hash_empty_long" "got=$got"
fi

cat >"$SCRATCH/simple.json" <<'JSON'
{"jobs":[{"name":"x","command":"true"}]}
JSON

got=$(jobforge hash --spec "$SCRATCH/simple.json" --format long 2>/tmp/err)
if [ "$got" = "6dac46094039d74fb389fd01d214271bd10c266fc0a99ebdda889e1e89d3059b" ]; then
    record_pass "hash_simple_long"
else
    record_fail "hash_simple_long" "got=$got"
fi

cat >"$SCRATCH/chain.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"c","command":"echo c","deps":["b"]}
]}
JSON

got=$(jobforge hash --spec "$SCRATCH/chain.json" --format long 2>/tmp/err)
if [ "$got" = "d0814ede1014a3c3b1f7b7c6c2a43065354bd029b6badabc9ccbc6423fa2fe33" ]; then
    record_pass "hash_chain_long"
else
    record_fail "hash_chain_long" "got=$got"
fi

got=$(jobforge hash --spec "$SCRATCH/chain.json" 2>/tmp/err)
if [ "$got" = "d0814ede1014" ]; then
    record_pass "hash_chain_short_default"
else
    record_fail "hash_chain_short_default" "got=$got"
fi
if [ ! -s /tmp/err ]; then
    record_pass "hash_chain_short_silent_stderr"
else
    record_fail "hash_chain_short_silent_stderr" "stderr=<<<$(cat /tmp/err)>>>"
fi

cat >"$SCRATCH/envdag.json" <<'JSON'
{"jobs":[
  {"name":"b","command":"echo b","deps":["a"],"env":{"Z":"1","A":"2"}},
  {"name":"a","command":"echo a","workdir":"/tmp"},
  {"name":"c","command":"echo c","deps":["b","a"]}
]}
JSON

got=$(jobforge hash --spec "$SCRATCH/envdag.json" --format long 2>/tmp/err)
if [ "$got" = "db700a730cce87eb646050e8a12f84efd93d71dd30403736c62c3be9bede41fd" ]; then
    record_pass "hash_envdag_long"
else
    record_fail "hash_envdag_long" "got=$got"
fi
if [ ! -s /tmp/err ]; then
    record_pass "hash_envdag_long_silent_stderr"
else
    record_fail "hash_envdag_long_silent_stderr" "stderr=<<<$(cat /tmp/err)>>>"
fi

bytes=$(jobforge hash --spec "$SCRATCH/chain.json" 2>/dev/null | wc -c)
if [ "$bytes" = "13" ]; then
    record_pass "hash_short_bytes"
else
    record_fail "hash_short_bytes" "bytes=$bytes"
fi

bytes=$(jobforge hash --spec "$SCRATCH/chain.json" --format long 2>/dev/null | wc -c)
if [ "$bytes" = "65" ]; then
    record_pass "hash_long_bytes"
else
    record_fail "hash_long_bytes" "bytes=$bytes"
fi

# Byte-order env sort: keys "Z" (0x5a), "_x" (0x5f), "a" (0x61)
cat >"$SCRATCH/bytesort.json" <<'JSON'
{"jobs":[{"name":"j","command":"true","env":{"a":"3","_x":"2","Z":"1"}}]}
JSON
got=$(jobforge hash --spec "$SCRATCH/bytesort.json" --format long 2>/tmp/err)
if [ "$got" = "332876ddde5e56f606f1cb726f760c43d22eba88877eb47698083ea5dfc79612" ]; then
    record_pass "hash_env_byte_sort"
else
    record_fail "hash_env_byte_sort" "got=$got"
fi

# Deps must preserve spec-declared order (not sorted).
cat >"$SCRATCH/depsBA.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["b","a"]}
]}
JSON
cat >"$SCRATCH/depsAB.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["a","b"]}
]}
JSON
got_ba=$(jobforge hash --spec "$SCRATCH/depsBA.json" --format long 2>/tmp/err)
got_ab=$(jobforge hash --spec "$SCRATCH/depsAB.json" --format long 2>/tmp/err)
if [ "$got_ba" = "85acc46be4d42a4a920ca4bbf94811239a290df093f7b435293608f662817e99" ] && \
   [ "$got_ab" = "2164a260e6c2d9efcc625d50a0514f8949d9e35a9cd76cc1dd2e361e9c082080" ] && \
   [ "$got_ba" != "$got_ab" ]; then
    record_pass "hash_deps_order_preserved"
else
    record_fail "hash_deps_order_preserved" "ba=$got_ba ab=$got_ab"
fi

# Workdir must participate in the hash.
cat >"$SCRATCH/wd_app.json" <<'JSON'
{"jobs":[{"name":"j","command":"true"}]}
JSON
cat >"$SCRATCH/wd_tmp.json" <<'JSON'
{"jobs":[{"name":"j","command":"true","workdir":"/tmp"}]}
JSON
got_app=$(jobforge hash --spec "$SCRATCH/wd_app.json" --format long 2>/tmp/err)
got_tmp=$(jobforge hash --spec "$SCRATCH/wd_tmp.json" --format long 2>/tmp/err)
if [ "$got_tmp" = "cbbd77d9a7e3e945ed7e178143297c010af9d9c3773706453b7c3ea5884c4a15" ] && \
   [ "$got_app" != "$got_tmp" ]; then
    record_pass "hash_workdir_participates"
else
    record_fail "hash_workdir_participates" "app=$got_app tmp=$got_tmp"
fi

cat >"$SCRATCH/chain_pretty.json" <<'JSON'
{
    "jobs": [
        { "name": "a", "command": "echo a" },
        { "name": "b", "command": "echo b", "deps": ["a"] },
        { "name": "c", "command": "echo c", "deps": ["b"] }
    ]
}
JSON
got_pretty=$(jobforge hash --spec "$SCRATCH/chain_pretty.json" --format long 2>/tmp/err)
got_compact=$(jobforge hash --spec "$SCRATCH/chain.json" --format long 2>/tmp/err)
if [ "$got_pretty" = "$got_compact" ]; then
    record_pass "hash_whitespace_stable"
else
    record_fail "hash_whitespace_stable" "pretty=$got_pretty compact=$got_compact"
fi

out=$(jobforge hash --spec "$SCRATCH/chain.json" --format md5 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "hash_bad_format"
else
    record_fail "hash_bad_format" "code=$code err=<<<$err>>>"
fi

out=$(jobforge hash 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "hash_missing_spec"
else
    record_fail "hash_missing_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge hash --spec "$SCRATCH/chain.json" --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "hash_rejects_only"
else
    record_fail "hash_rejects_only" "code=$code err=<<<$err>>>"
fi

# Unknown positional rejection: jobforge hash extra --spec ... must be rejected.
out=$(jobforge hash extra --spec "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "hash_rejects_positional"
else
    record_fail "hash_rejects_positional" "code=$code err=<<<$err>>>"
fi

# Env with empty value must still contribute: env={"K":""}
cat >"$SCRATCH/env_empty.json" <<'JSON'
{"jobs":[{"name":"j","command":"true","env":{"K":""}}]}
JSON
got=$(jobforge hash --spec "$SCRATCH/env_empty.json" --format long 2>/tmp/err)
if [ "$got" = "377f40269070dc571e092c9fcce9d923261c920fea8739fe7a7f552c3be32ed0" ]; then
    record_pass "hash_env_empty_value"
else
    record_fail "hash_env_empty_value" "got=$got"
fi

cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge hash --spec "$SCRATCH/cycle.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "hash_cycle"
else
    record_fail "hash_cycle" "code=$code err=<<<$err>>>"
fi

# graph DOT correction
cat >"$SCRATCH/dag.json" <<'JSON'
{"jobs":[
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"a","command":"echo a"},
  {"name":"c","command":"echo c","deps":["b","a"]}
]}
JSON
got=$(jobforge graph --spec "$SCRATCH/dag.json" 2>/tmp/err)
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n\t"a" [level="0" workdir="/app"];\n\t"b" [level="1" workdir="/app"];\n\t"c" [level="2" workdir="/app"];\n\t"a" -> "b";\n\t"b" -> "c";\n\t"a" -> "c";\n}')
if [ "$got" = "$expected" ]; then
    record_pass "dot_space_sep_attrs"
else
    record_fail "dot_space_sep_attrs" "got=<<<$got>>>"
fi

if ! printf '%s\n' "$got" | grep -q 'level="0",workdir'; then
    record_pass "dot_no_comma_attrs"
else
    record_fail "dot_no_comma_attrs" "got=<<<$got>>>"
fi

cat >"$SCRATCH/weird_workdir.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","workdir":"/tmp/a\"b\\c"}
]}
JSON
got=$(jobforge graph --spec "$SCRATCH/weird_workdir.json" 2>/tmp/err)
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n\t"a" [level="0" workdir="/tmp/a\\"b\\\\c"];\n}')
if [ "$got" = "$expected" ]; then
    record_pass "dot_workdir_escaping_space_sep"
else
    record_fail "dot_workdir_escaping_space_sep" "got=<<<$got>>>"
fi

got=$(jobforge graph --spec "$SCRATCH/dag.json" --format mermaid 2>/tmp/err)
expected=$(printf 'graph LR\n\t%%%% nodes=3 edges=3\n\ta["a"]\n\tb["b"]\n\tc["c"]\n\ta --> b\n\tb --> c\n\ta --> c')
if [ "$got" = "$expected" ]; then
    record_pass "mermaid_unchanged"
else
    record_fail "mermaid_unchanged" "got=<<<$got>>>"
fi

# Regressions
got=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/tmp/err)
expected=$'level 0: a\nlevel 1: b\nlevel 2: c'
if [ "$got" = "$expected" ]; then
    record_pass "regression_plan_text"
else
    record_fail "regression_plan_text" "got=<<<$got>>>"
fi

out=$(jobforge validate --spec "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$out" ]; then
    record_pass "regression_validate_silent"
else
    record_fail "regression_validate_silent" "code=$code out=<<<$out>>>"
fi

got=$(jobforge list --spec "$SCRATCH/chain.json" 2>/tmp/err)
expected=$(printf 'a\tlevel=0\tworkdir=/app\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=\nc\tlevel=2\tworkdir=/app\tdeps=b\tenv=')
if [ "$got" = "$expected" ]; then
    record_pass "regression_list_text"
else
    record_fail "regression_list_text" "got=<<<$got>>>"
fi

got=$(jobforge list --spec "$SCRATCH/empty.json" --format json 2>/tmp/err)
expected="{\"spec_path\":\"$SCRATCH/empty.json\",\"count\":0,\"jobs\":[]}"
if [ "$got" = "$expected" ] && [ ! -s /tmp/err ]; then
    record_pass "regression_list_json_empty_wrapper"
else
    record_fail "regression_list_json_empty_wrapper" "got=<<<$got>>> stderr=<<<$(cat /tmp/err)>>>"
fi

jobforge run --spec "$SCRATCH/chain.json" --results "$SCRATCH/chain.out.json" >/dev/null 2>&1
if [ -f "$SCRATCH/chain.out.json" ]; then
    order=$(python3 -c '
import json,sys
d=json.loads(open(sys.argv[1]).read(), object_pairs_hook=lambda p: p)
print(",".join(k for k,_ in d))' "$SCRATCH/chain.out.json")
    if [ "$order" = "on_failure,jobs" ]; then
        record_pass "regression_run_results_order"
    else
        record_fail "regression_run_results_order" "order=$order"
    fi
else
    record_fail "regression_run_results_order" "no results file"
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
