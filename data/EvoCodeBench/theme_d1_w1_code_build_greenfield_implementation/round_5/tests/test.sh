#!/bin/bash
# Round 5 tests for jobforge diff subcommand.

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

# --- equivalence ---
cat >"$SCRATCH/a.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]}
]}
JSON
cat >"$SCRATCH/a2.json" <<'JSON'
{
  "jobs": [
    {"name":"a","command":"echo a"},
    {"name":"b","command":"echo b","deps":["a"]}
  ]
}
JSON

out=$(jobforge diff --old "$SCRATCH/a.json" --new "$SCRATCH/a2.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$out" ]; then
    record_pass "diff_equiv_whitespace"
else
    record_fail "diff_equiv_whitespace" "code=$code out=<<<$out>>>"
fi

# Identical file to itself
out=$(jobforge diff --old "$SCRATCH/a.json" --new "$SCRATCH/a.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$out" ]; then
    record_pass "diff_equiv_identical"
else
    record_fail "diff_equiv_identical" "code=$code out=<<<$out>>>"
fi

# --- addition ---
cat >"$SCRATCH/add_old.json" <<'JSON'
{"jobs":[{"name":"a","command":"echo a"}]}
JSON
cat >"$SCRATCH/add_new.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/add_old.json" --new "$SCRATCH/add_new.json" 2>/tmp/err)
code=$?
expected=$'+ b'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_added_single"
else
    record_fail "diff_added_single" "code=$code out=<<<$out>>>"
fi

jobforge diff --old "$SCRATCH/add_old.json" --new "$SCRATCH/add_new.json" >"$SCRATCH/add.diff" 2>/tmp/err
code=$?
out=$(python3 -c 'import sys; print(open(sys.argv[1], "r", encoding="utf-8").read().rstrip("\n"), end="")' "$SCRATCH/add.diff")
last=$(tail -c 1 "$SCRATCH/add.diff" | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/add.diff")
if [ "$code" = "1" ] && [ "$out" = "$expected" ] && [ "$last" = "0a" ] && [ "$lines" = "1" ] && [ ! -s /tmp/err ]; then
    record_pass "diff_added_single_newline"
else
    record_fail "diff_added_single_newline" "code=$code out=<<<$out>>> last=$last lines=$lines stderr=<<<$(cat /tmp/err)>>>"
fi

# --- removal ---
out=$(jobforge diff --old "$SCRATCH/add_new.json" --new "$SCRATCH/add_old.json" 2>/tmp/err)
code=$?
expected=$'- b'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_removed_single"
else
    record_fail "diff_removed_single" "code=$code out=<<<$out>>>"
fi

# --- command change ---
cat >"$SCRATCH/cmd_old.json" <<'JSON'
{"jobs":[{"name":"a","command":"echo old"}]}
JSON
cat >"$SCRATCH/cmd_new.json" <<'JSON'
{"jobs":[{"name":"a","command":"echo new"}]}
JSON
out=$(jobforge diff --old "$SCRATCH/cmd_old.json" --new "$SCRATCH/cmd_new.json" 2>/tmp/err)
code=$?
expected=$'~ a command: echo old -> echo new'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_changed_command"
else
    record_fail "diff_changed_command" "code=$code out=<<<$out>>>"
fi

# --- workdir change ---
cat >"$SCRATCH/wd_old.json" <<'JSON'
{"jobs":[{"name":"a","command":"true"}]}
JSON
cat >"$SCRATCH/wd_new.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","workdir":"/tmp"}]}
JSON
out=$(jobforge diff --old "$SCRATCH/wd_old.json" --new "$SCRATCH/wd_new.json" 2>/tmp/err)
code=$?
expected=$'~ a workdir: /app -> /tmp'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_changed_workdir"
else
    record_fail "diff_changed_workdir" "code=$code out=<<<$out>>>"
fi

# --- deps change ---
cat >"$SCRATCH/deps_old.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true"},
  {"name":"c","command":"true","deps":["a","b"]}
]}
JSON
cat >"$SCRATCH/deps_new.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true"},
  {"name":"c","command":"true","deps":["b","a"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/deps_old.json" --new "$SCRATCH/deps_new.json" 2>/tmp/err)
code=$?
expected=$'~ c deps: [a,b] -> [b,a]'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_changed_deps_order"
else
    record_fail "diff_changed_deps_order" "code=$code out=<<<$out>>>"
fi

# --- env change (byte-sorted render) ---
cat >"$SCRATCH/env_old.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","env":{"X":"1"}}]}
JSON
cat >"$SCRATCH/env_new.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","env":{"X":"1","Y":"2"}}]}
JSON
out=$(jobforge diff --old "$SCRATCH/env_old.json" --new "$SCRATCH/env_new.json" 2>/tmp/err)
code=$?
expected=$'~ a env: {X=1} -> {X=1,Y=2}'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_changed_env_added"
else
    record_fail "diff_changed_env_added" "code=$code out=<<<$out>>>"
fi

# empty env renders as {}
cat >"$SCRATCH/env_emptyold.json" <<'JSON'
{"jobs":[{"name":"a","command":"true"}]}
JSON
cat >"$SCRATCH/env_emptynew.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","env":{"A":"1"}}]}
JSON
out=$(jobforge diff --old "$SCRATCH/env_emptyold.json" --new "$SCRATCH/env_emptynew.json" 2>/tmp/err)
code=$?
expected=$'~ a env: {} -> {A=1}'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_env_empty_brace"
else
    record_fail "diff_env_empty_brace" "code=$code out=<<<$out>>>"
fi

# --- level-only change: adding a new parent bumps a child's level ---
cat >"$SCRATCH/lvl_old.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
cat >"$SCRATCH/lvl_new.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"m","command":"true","deps":["a"]},
  {"name":"b","command":"true","deps":["m"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/lvl_old.json" --new "$SCRATCH/lvl_new.json" 2>/tmp/err)
code=$?
# Expected order:
# + m   (walk order of new: level 0=a, level 1=m, level 2=b — added is m)
# then changed b: deps [a] -> [m], level 1 -> 2
expected=$'+ m\n~ b deps: [a] -> [m]\n~ b level: 1 -> 2'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_add_and_level_change"
else
    record_fail "diff_add_and_level_change" "code=$code out=<<<$out>>>"
fi

# --- complex: add + remove + change in one go, verify ordering ---
cat >"$SCRATCH/mix_old.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"c","command":"echo c","deps":["b"]}
]}
JSON
cat >"$SCRATCH/mix_new.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo A"},
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"d","command":"echo d","deps":["b"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/mix_old.json" --new "$SCRATCH/mix_new.json" 2>/tmp/err)
code=$?
# Added (walk-order new): + d
# Removed (walk-order old): - c
# Changed (walk-order new): a command echo a -> echo A
expected=$'+ d\n- c\n~ a command: echo a -> echo A'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_mixed_ordering"
else
    record_fail "diff_mixed_ordering" "code=$code out=<<<$out>>>"
fi

jobforge diff --old "$SCRATCH/mix_old.json" --new "$SCRATCH/mix_new.json" >"$SCRATCH/mix.diff" 2>/tmp/err
code=$?
out=$(python3 -c 'import sys; print(open(sys.argv[1], "r", encoding="utf-8").read().rstrip("\n"), end="")' "$SCRATCH/mix.diff")
last=$(tail -c 1 "$SCRATCH/mix.diff" | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/mix.diff")
if [ "$code" = "1" ] && [ "$out" = "$expected" ] && [ "$last" = "0a" ] && [ "$lines" = "3" ] && [ ! -s /tmp/err ]; then
    record_pass "diff_mixed_ordering_newline"
else
    record_fail "diff_mixed_ordering_newline" "code=$code out=<<<$out>>> last=$last lines=$lines stderr=<<<$(cat /tmp/err)>>>"
fi

# --- field-order inside a single job ---
cat >"$SCRATCH/fo_old.json" <<'JSON'
{"jobs":[{"name":"a","command":"old","workdir":"/app","env":{"X":"1"}}]}
JSON
cat >"$SCRATCH/fo_new.json" <<'JSON'
{"jobs":[{"name":"a","command":"new","workdir":"/tmp","env":{"X":"2"}}]}
JSON
out=$(jobforge diff --old "$SCRATCH/fo_old.json" --new "$SCRATCH/fo_new.json" 2>/tmp/err)
code=$?
# Field order: workdir, command, deps, env, level. No deps and no level change.
expected=$'~ a workdir: /app -> /tmp\n~ a command: old -> new\n~ a env: {X=1} -> {X=2}'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_field_order"
else
    record_fail "diff_field_order" "code=$code out=<<<$out>>>"
fi

# --- error: missing --old ---
out=$(jobforge diff --new "$SCRATCH/a.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "diff_missing_old"
else
    record_fail "diff_missing_old" "code=$code err=<<<$err>>>"
fi

# --- error: missing --new ---
out=$(jobforge diff --old "$SCRATCH/a.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "diff_missing_new"
else
    record_fail "diff_missing_new" "code=$code err=<<<$err>>>"
fi

# --- error: invalid old spec has old: prefix ---
cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/cycle.json" --new "$SCRATCH/a.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: old: cycle: a -> b -> a" ]; then
    record_pass "diff_error_old_cycle"
else
    record_fail "diff_error_old_cycle" "code=$code err=<<<$err>>>"
fi

jobforge diff --old "$SCRATCH/cycle.json" --new "$SCRATCH/a.json" >"$SCRATCH/old.err.out" 2>"$SCRATCH/old.err"
code=$?
stdout_bytes=$(wc -c < "$SCRATCH/old.err.out")
err=$(python3 -c 'import sys; print(open(sys.argv[1], "r", encoding="utf-8").read().rstrip("\n"), end="")' "$SCRATCH/old.err")
last=$(tail -c 1 "$SCRATCH/old.err" | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/old.err")
if [ "$code" = "2" ] && [ "$stdout_bytes" = "0" ] && [ "$err" = "error: old: cycle: a -> b -> a" ] && [ "$last" = "0a" ] && [ "$lines" = "1" ]; then
    record_pass "diff_error_old_cycle_single_line"
else
    record_fail "diff_error_old_cycle_single_line" "code=$code stdout_bytes=$stdout_bytes err=<<<$err>>> last=$last lines=$lines"
fi

# --- error: invalid new spec has new: prefix (old is valid) ---
out=$(jobforge diff --old "$SCRATCH/a.json" --new "$SCRATCH/cycle.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: new: cycle: a -> b -> a" ]; then
    record_pass "diff_error_new_cycle"
else
    record_fail "diff_error_new_cycle" "code=$code err=<<<$err>>>"
fi

# --- error: both invalid, old first ---
cat >"$SCRATCH/cycle2.json" <<'JSON'
{"jobs":[
  {"name":"x","command":"true","deps":["y"]},
  {"name":"y","command":"true","deps":["x"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/cycle.json" --new "$SCRATCH/cycle2.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: old: cycle: a -> b -> a" ]; then
    record_pass "diff_error_old_wins"
else
    record_fail "diff_error_old_wins" "code=$code err=<<<$err>>>"
fi

# --- rejects --only ---
out=$(jobforge diff --old "$SCRATCH/a.json" --new "$SCRATCH/a.json" --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "diff_rejects_only"
else
    record_fail "diff_rejects_only" "code=$code err=<<<$err>>>"
fi

# --- exit-code guarantees on equivalent: 0 bytes stdout ---
bytes=$(jobforge diff --old "$SCRATCH/a.json" --new "$SCRATCH/a2.json" 2>/dev/null | wc -c)
if [ "$bytes" = "0" ]; then
    record_pass "diff_equiv_zero_bytes"
else
    record_fail "diff_equiv_zero_bytes" "bytes=$bytes"
fi

# --- multi-added and multi-removed ordering ---
cat >"$SCRATCH/multi_old.json" <<'JSON'
{"jobs":[
  {"name":"x","command":"true"},
  {"name":"y","command":"true"},
  {"name":"z","command":"true"}
]}
JSON
cat >"$SCRATCH/multi_new.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true"},
  {"name":"x","command":"true"}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/multi_old.json" --new "$SCRATCH/multi_new.json" 2>/tmp/err)
code=$?
# walk order new = a,b,x (all level 0, byte-sort). added in that order: a,b
# walk order old = x,y,z. removed in that order: y,z
expected=$'+ a\n+ b\n- y\n- z'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_multi_add_remove"
else
    record_fail "diff_multi_add_remove" "code=$code out=<<<$out>>>"
fi

# --- only level change (no tuple change) ---
# If we reorganize deps so that a middle job's level shifts but nothing else
# about it changes, only a level line should be emitted for that job.
cat >"$SCRATCH/lvlonly_old.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true"}
]}
JSON
cat >"$SCRATCH/lvlonly_new.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge diff --old "$SCRATCH/lvlonly_old.json" --new "$SCRATCH/lvlonly_new.json" 2>/tmp/err)
code=$?
# b: deps [] -> [a], level 0 -> 1. No add/remove.
expected=$'~ b deps: [] -> [a]\n~ b level: 0 -> 1'
if [ "$code" = "1" ] && [ "$out" = "$expected" ]; then
    record_pass "diff_deps_and_level"
else
    record_fail "diff_deps_and_level" "code=$code out=<<<$out>>>"
fi

# --- invalid JSON validate error forwarded with old: prefix ---
echo 'not json' >"$SCRATCH/bad.json"
out=$(jobforge diff --old "$SCRATCH/bad.json" --new "$SCRATCH/a.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && printf '%s' "$err" | grep -q '^error: old: '; then
    record_pass "diff_error_invalid_json_old"
else
    record_fail "diff_error_invalid_json_old" "code=$code err=<<<$err>>>"
fi

# --- equivalent specs: absolutely 0 bytes, exit 0, no stderr ---
err_bytes=$(jobforge diff --old "$SCRATCH/a.json" --new "$SCRATCH/a2.json" 2>&1 >/dev/null | wc -c)
if [ "$err_bytes" = "0" ]; then
    record_pass "diff_equiv_no_stderr"
else
    record_fail "diff_equiv_no_stderr" "stderr_bytes=$err_bytes"
fi

# --- Regressions ---
got=$(jobforge hash --spec "$SCRATCH/a.json" --format long 2>/tmp/err)
if [ ${#got} = 64 ]; then
    record_pass "regression_hash_long_len"
else
    record_fail "regression_hash_long_len" "len=${#got}"
fi

got=$(jobforge graph --spec "$SCRATCH/a.json" 2>/tmp/err | head -1)
if [ "$got" = "digraph jobforge {" ]; then
    record_pass "regression_graph_dot_header"
else
    record_fail "regression_graph_dot_header" "got=<<<$got>>>"
fi

# round-3 DOT attr-sep regression (space, not comma)
if jobforge graph --spec "$SCRATCH/a.json" 2>/dev/null | grep -qF 'level="0" workdir'; then
    record_pass "regression_dot_space_sep"
else
    record_fail "regression_dot_space_sep" ""
fi

got=$(jobforge list --spec "$SCRATCH/a.json" 2>/tmp/err)
expected=$(printf 'a\tlevel=0\tworkdir=/app\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=')
if [ "$got" = "$expected" ]; then
    record_pass "regression_list_text"
else
    record_fail "regression_list_text" "got=<<<$got>>>"
fi

got=$(jobforge plan --spec "$SCRATCH/a.json" 2>/tmp/err)
expected=$'level 0: a\nlevel 1: b'
if [ "$got" = "$expected" ]; then
    record_pass "regression_plan_text"
else
    record_fail "regression_plan_text" "got=<<<$got>>>"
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
