#!/bin/bash
# Round 3 tests for jobforge: graph subcommand (dot + mermaid),
# plus regression of round-1 and round-2 behaviors.

PASS=0
FAIL=0
FAILED_CASES=()

record_pass() { PASS=$((PASS+1)); echo "[PASS] $1"; }
record_fail() { FAIL=$((FAIL+1)); FAILED_CASES+=("$1"); echo "[FAIL] $1: $2"; }

# --- sanity: binary exists & builds ---
if [ ! -x /usr/local/bin/jobforge ] && [ -d /app/cmd/jobforge ]; then
    (cd /app && go build -o /usr/local/bin/jobforge ./cmd/jobforge) 2>/tmp/build.err || true
fi

if [ ! -x /usr/local/bin/jobforge ]; then
    record_fail "binary_present" "/usr/local/bin/jobforge not found"
else
    record_pass "binary_present"
fi

SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT

# ============================================================
# graph --format dot
# ============================================================

cat >"$SCRATCH/dag.json" <<'JSON'
{"jobs":[
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"a","command":"echo a"},
  {"name":"c","command":"echo c","deps":["b","a"]}
]}
JSON

got=$(jobforge graph --spec "$SCRATCH/dag.json" 2>/tmp/err)
code=$?
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n\t"a" [level="0",workdir="/app"];\n\t"b" [level="1",workdir="/app"];\n\t"c" [level="2",workdir="/app"];\n\t"a" -> "b";\n\t"b" -> "c";\n\t"a" -> "c";\n}')
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "dot_basic"
else
    record_fail "dot_basic" "code=$code got=<<<$got>>>"
fi

got_default=$(jobforge graph --spec "$SCRATCH/dag.json" 2>/tmp/err)
got_dot=$(jobforge graph --spec "$SCRATCH/dag.json" --format dot 2>/tmp/err)
if [ "$got_default" = "$got_dot" ]; then
    record_pass "dot_default_format"
else
    record_fail "dot_default_format" "default!=dot"
fi

cat >"$SCRATCH/weird_workdir.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","workdir":"/tmp/a\"b\\c"}
]}
JSON
got=$(jobforge graph --spec "$SCRATCH/weird_workdir.json" 2>/tmp/err)
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n\t"a" [level="0",workdir="/tmp/a\\"b\\\\c"];\n}')
if [ "$got" = "$expected" ]; then
    record_pass "dot_workdir_escaping"
else
    record_fail "dot_workdir_escaping" "got=<<<$got>>>"
fi

jobforge graph --spec "$SCRATCH/dag.json" > "$SCRATCH/dag.dot"
last=$(tail -c 1 "$SCRATCH/dag.dot" | od -An -tx1 | tr -d ' ')
prev=$(tail -c 2 "$SCRATCH/dag.dot" | head -c 1 | od -An -tx1 | tr -d ' ')
if [ "$last" = "0a" ] && [ "$prev" = "7d" ]; then
    record_pass "dot_trailing_newline_after_brace"
else
    record_fail "dot_trailing_newline_after_brace" "last=$last prev=$prev"
fi

# ============================================================
# graph --format mermaid
# ============================================================

got=$(jobforge graph --spec "$SCRATCH/dag.json" --format mermaid 2>/tmp/err)
code=$?
expected=$(printf 'graph LR\n\t%%%% nodes=3 edges=3\n\ta["a"]\n\tb["b"]\n\tc["c"]\n\ta --> b\n\tb --> c\n\ta --> c')
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "mermaid_basic"
else
    record_fail "mermaid_basic" "code=$code got=<<<$got>>>"
fi

jobforge graph --spec "$SCRATCH/dag.json" --format mermaid > "$SCRATCH/dag.mmd"
last=$(tail -c 1 "$SCRATCH/dag.mmd" | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/dag.mmd")
if [ "$last" = "0a" ] && [ "$lines" = "8" ]; then
    record_pass "mermaid_trailing_newline"
else
    record_fail "mermaid_trailing_newline" "last=$last lines=$lines"
fi

# ============================================================
# Empty spec
# ============================================================

cat >"$SCRATCH/empty.json" <<'JSON'
{"jobs":[]}
JSON

got=$(jobforge graph --spec "$SCRATCH/empty.json" 2>/tmp/err)
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n}')
if [ "$got" = "$expected" ]; then
    record_pass "dot_empty_spec"
else
    record_fail "dot_empty_spec" "got=<<<$got>>>"
fi

jobforge graph --spec "$SCRATCH/empty.json" > "$SCRATCH/empty.dot"
last=$(tail -c 1 "$SCRATCH/empty.dot" | od -An -tx1 | tr -d ' ')
prev=$(tail -c 2 "$SCRATCH/empty.dot" | head -c 1 | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/empty.dot")
if [ "$last" = "0a" ] && [ "$prev" = "7d" ] && [ "$lines" = "3" ]; then
    record_pass "dot_empty_trailing_newline"
else
    record_fail "dot_empty_trailing_newline" "last=$last prev=$prev lines=$lines"
fi

got=$(jobforge graph --spec "$SCRATCH/empty.json" --format mermaid 2>/tmp/err)
expected=$(printf 'graph LR\n\t%%%% nodes=0 edges=0')
if [ "$got" = "$expected" ]; then
    record_pass "mermaid_empty_spec"
else
    record_fail "mermaid_empty_spec" "got=<<<$got>>>"
fi

jobforge graph --spec "$SCRATCH/empty.json" --format mermaid > "$SCRATCH/empty.mmd"
last=$(tail -c 1 "$SCRATCH/empty.mmd" | od -An -tx1 | tr -d ' ')
if [ "$last" = "0a" ]; then
    record_pass "mermaid_empty_trailing_newline"
else
    record_fail "mermaid_empty_trailing_newline" "last=$last"
fi

jobforge list --spec "$SCRATCH/empty.json" --format json > "$SCRATCH/empty_list.json" 2>/tmp/err
code=$?
got=$(python3 -c 'import sys; print(open(sys.argv[1], "r", encoding="utf-8").read().rstrip("\n"), end="")' "$SCRATCH/empty_list.json")
last=$(tail -c 1 "$SCRATCH/empty_list.json" | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/empty_list.json")
expected="{\"spec_path\":\"$SCRATCH/empty.json\",\"count\":0,\"jobs\":[]}"
if [ "$code" = "0" ] && [ "$got" = "$expected" ] && [ "$last" = "0a" ] && [ "$lines" = "1" ]; then
    record_pass "regression_list_json_empty_wrapper"
else
    record_fail "regression_list_json_empty_wrapper" "code=$code got=<<<$got>>> last=$last lines=$lines"
fi

# ============================================================
# deps preserve spec-declared order (not sorted)
# ============================================================

cat >"$SCRATCH/deps_order.json" <<'JSON'
{"jobs":[
  {"name":"m","command":"true"},
  {"name":"k","command":"true"},
  {"name":"z","command":"true","deps":["m","k"]}
]}
JSON
got=$(jobforge graph --spec "$SCRATCH/deps_order.json" 2>/tmp/err)
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n\t"k" [level="0",workdir="/app"];\n\t"m" [level="0",workdir="/app"];\n\t"z" [level="1",workdir="/app"];\n\t"m" -> "z";\n\t"k" -> "z";\n}')
if [ "$got" = "$expected" ]; then
    record_pass "dot_deps_spec_order"
else
    record_fail "dot_deps_spec_order" "got=<<<$got>>>"
fi

# ============================================================
# mermaid: - in name -> _ in id, label preserves original
# ============================================================

cat >"$SCRATCH/dash.json" <<'JSON'
{"jobs":[
  {"name":"a-b","command":"true"},
  {"name":"c","command":"true","deps":["a-b"]}
]}
JSON
got=$(jobforge graph --spec "$SCRATCH/dash.json" --format mermaid 2>/tmp/err)
expected=$(printf 'graph LR\n\t%%%% nodes=2 edges=1\n\ta_b["a-b"]\n\tc["c"]\n\ta_b --> c')
if [ "$got" = "$expected" ]; then
    record_pass "mermaid_dash_to_underscore"
else
    record_fail "mermaid_dash_to_underscore" "got=<<<$got>>>"
fi

got=$(jobforge graph --spec "$SCRATCH/dash.json" 2>/tmp/err)
if printf '%s\n' "$got" | grep -q '"a-b" -> "c";'; then
    record_pass "dot_dash_preserved"
else
    record_fail "dot_dash_preserved" "got=<<<$got>>>"
fi

# ============================================================
# --only filter
# ============================================================

cat >"$SCRATCH/only.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["a"]},
  {"name":"d","command":"true","deps":["b","c"]}
]}
JSON

got=$(jobforge graph --spec "$SCRATCH/only.json" --only d 2>/tmp/err)
code=$?
expected=$(printf 'digraph jobforge {\n\trankdir=LR;\n\t"a" [level="0",workdir="/app"];\n\t"b" [level="1",workdir="/app"];\n\t"c" [level="1",workdir="/app"];\n\t"d" [level="2",workdir="/app"];\n\t"a" -> "b";\n\t"a" -> "c";\n\t"b" -> "d";\n\t"c" -> "d";\n}')
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "dot_only_transitive"
else
    record_fail "dot_only_transitive" "code=$code got=<<<$got>>>"
fi

got=$(jobforge graph --spec "$SCRATCH/only.json" --only b 2>/tmp/err)
if printf '%s\n' "$got" | grep -q '"a" -> "b";' \
   && ! printf '%s\n' "$got" | grep -q '"c"' \
   && ! printf '%s\n' "$got" | grep -q '"d"' \
   && ! printf '%s\n' "$got" | grep -q '"b" -> "d";' ; then
    record_pass "dot_only_closed_edges"
else
    record_fail "dot_only_closed_edges" "got=<<<$got>>>"
fi

out=$(jobforge graph --spec "$SCRATCH/only.json" --only foo 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: unknown_dep: unknown dep in --only: foo" ]; then
    record_pass "graph_only_unknown"
else
    record_fail "graph_only_unknown" "code=$code err=<<<$err>>>"
fi

got=$(jobforge graph --spec "$SCRATCH/only.json" --only b,b,b --format mermaid 2>/tmp/err)
expected=$(printf 'graph LR\n\t%%%% nodes=2 edges=1\n\ta["a"]\n\tb["b"]\n\ta --> b')
if [ "$got" = "$expected" ]; then
    record_pass "graph_only_dedup"
else
    record_fail "graph_only_dedup" "got=<<<$got>>>"
fi

# ============================================================
# Error handling
# ============================================================

out=$(jobforge graph --spec "$SCRATCH/dag.json" --format svg 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "graph_bad_format"
else
    record_fail "graph_bad_format" "code=$code err=<<<$err>>>"
fi

out=$(jobforge graph 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "graph_missing_spec"
else
    record_fail "graph_missing_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge graph --spec "$SCRATCH/dag.json" --results "$SCRATCH/x.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "graph_extra_flag"
else
    record_fail "graph_extra_flag" "code=$code err=<<<$err>>>"
fi

out=$(jobforge graph --spec "$SCRATCH/dag.json" extra 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "graph_positional"
else
    record_fail "graph_positional" "code=$code err=<<<$err>>>"
fi

cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge graph --spec "$SCRATCH/cycle.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "graph_cycle"
else
    record_fail "graph_cycle" "code=$code err=<<<$err>>>"
fi

out=$(jobforge graph --spec "$SCRATCH/cycle.json" --only foo 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "graph_invalid_spec_wins"
else
    record_fail "graph_invalid_spec_wins" "code=$code err=<<<$err>>>"
fi

out=$(jobforge graph --spec "$SCRATCH/nope.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && printf '%s' "$err" | grep -q '^error: spec_not_found: cannot read spec:'; then
    record_pass "graph_spec_not_found"
else
    record_fail "graph_spec_not_found" "code=$code err=<<<$err>>>"
fi

# ============================================================
# Regression: round 1 and round 2 still work
# ============================================================

cat >"$SCRATCH/chain.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"c","command":"echo c","deps":["b"]}
]}
JSON

got=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/tmp/e)
code=$?
expected=$'level 0: a\nlevel 1: b\nlevel 2: c'
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "regression_plan_text"
else
    record_fail "regression_plan_text" "code=$code got=<<<$got>>>"
fi

jobforge run --spec "$SCRATCH/chain.json" --results "$SCRATCH/chain.out.json" >/dev/null 2>&1
code=$?
if [ "$code" = "0" ] && [ -f "$SCRATCH/chain.out.json" ]; then
    order=$(python3 -c '
import json,sys
d=json.loads(open(sys.argv[1]).read(), object_pairs_hook=lambda p: p)
print(",".join(k for k,_ in d))' "$SCRATCH/chain.out.json")
    if [ "$order" = "on_failure,jobs" ]; then
        record_pass "regression_run_results_key_order"
    else
        record_fail "regression_run_results_key_order" "order=$order"
    fi
else
    record_fail "regression_run_results_key_order" "code=$code"
fi

out=$(jobforge validate --spec "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "0" ] && [ -z "$out" ] && [ -z "$err" ]; then
    record_pass "regression_validate_silent"
else
    record_fail "regression_validate_silent" "code=$code stdout=<<<$out>>> stderr=<<<$err>>>"
fi

got=$(jobforge list --spec "$SCRATCH/chain.json" 2>/tmp/err)
expected=$(printf 'a\tlevel=0\tworkdir=/app\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=\nc\tlevel=2\tworkdir=/app\tdeps=b\tenv=')
if [ "$got" = "$expected" ]; then
    record_pass "regression_list_text"
else
    record_fail "regression_list_text" "got=<<<$got>>>"
fi

cat >"$SCRATCH/multiscc.json" <<'JSON'
{"jobs":[
  {"name":"m","command":"true","deps":["n"]},
  {"name":"n","command":"true","deps":["m"]},
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge plan --spec "$SCRATCH/multiscc.json" 2>&1 1>/dev/null)
code=$?
if [ "$code" = "2" ] && printf '%s' "$out" | grep -q '^error: cycle: a -> b -> a$'; then
    record_pass "regression_multi_scc_cycle"
else
    record_fail "regression_multi_scc_cycle" "code=$code out=<<<$out>>>"
fi

cat >"$SCRATCH/case.json" <<'JSON'
{"jobs":[
  {"name":"apple","command":"true"},
  {"name":"Apple","command":"true"},
  {"name":"Zebra","command":"true"}
]}
JSON
got=$(jobforge plan --spec "$SCRATCH/case.json" 2>/tmp/e)
expected='level 0: Apple, Zebra, apple'
if [ "$got" = "$expected" ]; then
    record_pass "regression_case_sensitive_sort"
else
    record_fail "regression_case_sensitive_sort" "got=<<<$got>>>"
fi

# ============================================================
# summary + reward
# ============================================================
TOTAL=$((PASS+FAIL))
echo "----"
echo "Results: $PASS passed, $FAIL failed (total $TOTAL)"
if [ "$FAIL" -gt 0 ]; then
    echo "Failed cases:"
    for c in "${FAILED_CASES[@]}"; do echo "  - $c"; done
fi

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ] && [ "$TOTAL" -gt 0 ]; then
    echo "1" >/logs/verifier/reward.txt
else
    echo "0" >/logs/verifier/reward.txt
fi
exit 0
