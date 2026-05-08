#!/bin/bash
# Round 8 tests for jobforge:
#  - breaking change to `plan --format text`: L<N> [<names>]
#  - new subcommand `ancestors`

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

# ---------- specs ----------

cat >"$SCRATCH/empty.json" <<'JSON'
{"jobs":[]}
JSON

cat >"$SCRATCH/single.json" <<'JSON'
{"jobs":[{"name":"x","command":"true"}]}
JSON

cat >"$SCRATCH/chain.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["b"]}
]}
JSON

cat >"$SCRATCH/diamond.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["a"]},
  {"name":"d","command":"true","deps":["b","c"]}
]}
JSON

cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON

# ---------- plan text breaking change ----------

# Empty spec: zero bytes on stdout
got=$(jobforge plan --spec "$SCRATCH/empty.json" 2>/tmp/err)
bytes=$(jobforge plan --spec "$SCRATCH/empty.json" 2>/dev/null | wc -c)
if [ -z "$got" ] && [ "$bytes" = "0" ]; then
    record_pass "plan_text_empty_zero_bytes"
else
    record_fail "plan_text_empty_zero_bytes" "got=<<<$got>>> bytes=$bytes"
fi

# Single job
got=$(jobforge plan --spec "$SCRATCH/single.json" 2>/tmp/err)
expected='L0 [x]'
if [ "$got" = "$expected" ]; then
    record_pass "plan_text_single"
else
    record_fail "plan_text_single" "got=<<<$got>>>"
fi

# Chain: three levels
got=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/tmp/err)
expected=$'L0 [a]\nL1 [b]\nL2 [c]'
if [ "$got" = "$expected" ]; then
    record_pass "plan_text_chain"
else
    record_fail "plan_text_chain" "got=<<<$got>>>"
fi

# Diamond: byte-order within a level
got=$(jobforge plan --spec "$SCRATCH/diamond.json" 2>/tmp/err)
expected=$'L0 [a]\nL1 [b, c]\nL2 [d]'
if [ "$got" = "$expected" ]; then
    record_pass "plan_text_diamond"
else
    record_fail "plan_text_diamond" "got=<<<$got>>>"
fi

# Exact byte count for chain: "L0 [a]\nL1 [b]\nL2 [c]\n" = 7*3 = 21 bytes
bytes=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/dev/null | wc -c)
if [ "$bytes" = "21" ]; then
    record_pass "plan_text_chain_bytes"
else
    record_fail "plan_text_chain_bytes" "bytes=$bytes"
fi

# Old format must be gone
got=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/dev/null | head -1)
if [ "$got" != "level 0: a" ]; then
    record_pass "plan_text_no_old_format"
else
    record_fail "plan_text_no_old_format" "got=<<<$got>>>"
fi

# Must start with L
first_byte=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/dev/null | head -c 1)
if [ "$first_byte" = "L" ]; then
    record_pass "plan_text_starts_L"
else
    record_fail "plan_text_starts_L" "first=<<<$first_byte>>>"
fi

# plan --format json unchanged
got=$(jobforge plan --spec "$SCRATCH/chain.json" --format json 2>/tmp/err)
if [ "$got" = '{"levels":[["a"],["b"],["c"]]}' ]; then
    record_pass "plan_json_unchanged"
else
    record_fail "plan_json_unchanged" "got=<<<$got>>>"
fi

got=$(jobforge plan --spec "$SCRATCH/empty.json" --format json 2>/tmp/err)
if [ "$got" = '{"levels":[]}' ]; then
    record_pass "plan_json_empty_unchanged"
else
    record_fail "plan_json_empty_unchanged" "got=<<<$got>>>"
fi

# ---------- ancestors subcommand ----------

# Root job: no ancestors -> zero bytes stdout
got=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job a 2>/tmp/err)
bytes=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job a 2>/dev/null | wc -c)
if [ -z "$got" ] && [ "$bytes" = "0" ]; then
    record_pass "ancestors_text_root_empty"
else
    record_fail "ancestors_text_root_empty" "got=<<<$got>>> bytes=$bytes"
fi

jobforge ancestors --spec "$SCRATCH/chain.json" --job a >"$SCRATCH/anc-root.txt" 2>"$SCRATCH/anc-root.err"
root_text_bytes=$(wc -c <"$SCRATCH/anc-root.txt" | tr -d ' ')
root_text_err_bytes=$(wc -c <"$SCRATCH/anc-root.err" | tr -d ' ')
if [ "$root_text_bytes" = "0" ] && [ "$root_text_err_bytes" = "0" ]; then
    record_pass "ancestors_text_root_exact"
else
    record_fail "ancestors_text_root_exact" "bytes=$root_text_bytes err_bytes=$root_text_err_bytes"
fi

# Chain middle job b -> [a]
got=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job b 2>/tmp/err)
if [ "$got" = "a" ]; then
    record_pass "ancestors_text_mid"
else
    record_fail "ancestors_text_mid" "got=<<<$got>>>"
fi

# Chain sink c -> [a, b] walk order
got=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job c 2>/tmp/err)
expected=$'a\nb'
if [ "$got" = "$expected" ]; then
    record_pass "ancestors_text_chain_sink"
else
    record_fail "ancestors_text_chain_sink" "got=<<<$got>>>"
fi

jobforge ancestors --spec "$SCRATCH/chain.json" --job c >"$SCRATCH/anc-chain.txt" 2>"$SCRATCH/anc-chain.err"
chain_text=$(tr -d '\n' <"$SCRATCH/anc-chain.txt")
chain_text_tail=$(tail -c 1 "$SCRATCH/anc-chain.txt" | od -An -tx1 | tr -d ' \n')
chain_text_lines=$(wc -l <"$SCRATCH/anc-chain.txt" | tr -d ' ')
chain_text_err_bytes=$(wc -c <"$SCRATCH/anc-chain.err" | tr -d ' ')
if [ "$chain_text" = "ab" ] && [ "$chain_text_tail" = "0a" ] && [ "$chain_text_lines" = "2" ] && [ "$chain_text_err_bytes" = "0" ]; then
    record_pass "ancestors_text_chain_exact"
else
    record_fail "ancestors_text_chain_exact" "text=<<<$chain_text>>> tail=$chain_text_tail lines=$chain_text_lines err_bytes=$chain_text_err_bytes"
fi

# Diamond sink d -> ancestors {a, b, c}, walk order = a, b, c
got=$(jobforge ancestors --spec "$SCRATCH/diamond.json" --job d 2>/tmp/err)
expected=$'a\nb\nc'
if [ "$got" = "$expected" ]; then
    record_pass "ancestors_text_diamond"
else
    record_fail "ancestors_text_diamond" "got=<<<$got>>>"
fi

# JSON root: []
got=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job a --format json 2>/tmp/err)
if [ "$got" = '[]' ]; then
    record_pass "ancestors_json_root_empty"
else
    record_fail "ancestors_json_root_empty" "got=<<<$got>>>"
fi

jobforge ancestors --spec "$SCRATCH/chain.json" --job a --format json >"$SCRATCH/anc-root.json" 2>"$SCRATCH/anc-root-json.err"
root_json=$(tr -d '\n' <"$SCRATCH/anc-root.json")
root_json_tail=$(tail -c 1 "$SCRATCH/anc-root.json" | od -An -tx1 | tr -d ' \n')
root_json_lines=$(wc -l <"$SCRATCH/anc-root.json" | tr -d ' ')
root_json_err_bytes=$(wc -c <"$SCRATCH/anc-root-json.err" | tr -d ' ')
if [ "$root_json" = '[]' ] && [ "$root_json_tail" = "0a" ] && [ "$root_json_lines" = "1" ] && [ "$root_json_err_bytes" = "0" ]; then
    record_pass "ancestors_json_root_exact"
else
    record_fail "ancestors_json_root_exact" "json=<<<$root_json>>> tail=$root_json_tail lines=$root_json_lines err_bytes=$root_json_err_bytes"
fi

# JSON chain sink c: ["a","b"]
got=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job c --format json 2>/tmp/err)
if [ "$got" = '["a","b"]' ]; then
    record_pass "ancestors_json_chain_sink"
else
    record_fail "ancestors_json_chain_sink" "got=<<<$got>>>"
fi

# JSON diamond sink: ["a","b","c"]
got=$(jobforge ancestors --spec "$SCRATCH/diamond.json" --job d --format json 2>/tmp/err)
if [ "$got" = '["a","b","c"]' ]; then
    record_pass "ancestors_json_diamond"
else
    record_fail "ancestors_json_diamond" "got=<<<$got>>>"
fi

# Text trailing newline byte check (chain c: "a\nb\n" = 4 bytes)
bytes=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job c 2>/dev/null | wc -c)
if [ "$bytes" = "4" ]; then
    record_pass "ancestors_text_bytes"
else
    record_fail "ancestors_text_bytes" "bytes=$bytes"
fi

# JSON trailing newline (hex tail "]\n" = 5d0a)
hex_tail=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job c --format json 2>/dev/null | tail -c 2 | od -An -tx1 | tr -d ' \n')
if [ "$hex_tail" = "5d0a" ]; then
    record_pass "ancestors_json_trailing_newline"
else
    record_fail "ancestors_json_trailing_newline" "hex=$hex_tail"
fi

# Empty []\n bytes check (3 bytes: '[', ']', '\n')
bytes=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job a --format json 2>/dev/null | wc -c)
if [ "$bytes" = "3" ]; then
    record_pass "ancestors_json_empty_bytes"
else
    record_fail "ancestors_json_empty_bytes" "bytes=$bytes"
fi

# ---------- ancestors errors ----------

# missing --spec
out=$(jobforge ancestors --job a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "ancestors_missing_spec"
else
    record_fail "ancestors_missing_spec" "code=$code err=<<<$err>>>"
fi

# missing --job
out=$(jobforge ancestors --spec "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: --job required" ]; then
    record_pass "ancestors_missing_job"
else
    record_fail "ancestors_missing_job" "code=$code err=<<<$err>>>"
fi

# unknown job
out=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job zzz 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: unknown_job: zzz" ]; then
    record_pass "ancestors_unknown_job"
else
    record_fail "ancestors_unknown_job" "code=$code err=<<<$err>>>"
fi

# bad --format
out=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job b --format xml 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "ancestors_bad_format"
else
    record_fail "ancestors_bad_format" "code=$code err=<<<$err>>>"
fi

# rejects --only
out=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job b --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "ancestors_rejects_only"
else
    record_fail "ancestors_rejects_only" "code=$code err=<<<$err>>>"
fi

# rejects unknown flag
out=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job b --bogus x 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "ancestors_rejects_unknown_flag"
else
    record_fail "ancestors_rejects_unknown_flag" "code=$code err=<<<$err>>>"
fi

# rejects positional
out=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job b extra 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "ancestors_rejects_positional"
else
    record_fail "ancestors_rejects_positional" "code=$code err=<<<$err>>>"
fi

# cycle error (same code path)
out=$(jobforge ancestors --spec "$SCRATCH/cycle.json" --job a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "ancestors_cycle"
else
    record_fail "ancestors_cycle" "code=$code err=<<<$err>>>"
fi

# ---------- regressions: other subcommands unchanged ----------

# list text regression
got=$(jobforge list --spec "$SCRATCH/chain.json" 2>/tmp/err | head -1 | awk '{print $1}')
if [ "$got" = "a" ]; then
    record_pass "regression_list"
else
    record_fail "regression_list" "got=<<<$got>>>"
fi

# validate
jobforge validate --spec "$SCRATCH/chain.json" >/dev/null 2>&1
if [ $? -eq 0 ]; then
    record_pass "regression_validate"
else
    record_fail "regression_validate" "nonzero exit"
fi

# schedule (round 6)
got=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 1 2>/tmp/err | head -1)
if [ "$got" = "makespan=3" ]; then
    record_pass "regression_schedule"
else
    record_fail "regression_schedule" "got=<<<$got>>>"
fi

# critical (round 7)
got=$(jobforge critical --spec "$SCRATCH/chain.json" 2>/tmp/err | head -1)
if [ "$got" = "length=3" ]; then
    record_pass "regression_critical"
else
    record_fail "regression_critical" "got=<<<$got>>>"
fi

# diff (round 5)
got=$(jobforge diff --old "$SCRATCH/chain.json" --new "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$got" ]; then
    record_pass "regression_diff"
else
    record_fail "regression_diff" "code=$code out=<<<$got>>>"
fi

# hash (round 4) — just check short hex is 12 hex chars
got=$(jobforge hash --spec "$SCRATCH/chain.json" 2>/tmp/err)
if [[ "$got" =~ ^[0-9a-f]{12}$ ]]; then
    record_pass "regression_hash"
else
    record_fail "regression_hash" "got=<<<$got>>>"
fi

# graph dot (round 3)
got=$(jobforge graph --spec "$SCRATCH/chain.json" --format dot 2>/tmp/err | head -1)
if [ "$got" = "digraph jobforge {" ]; then
    record_pass "regression_graph"
else
    record_fail "regression_graph" "got=<<<$got>>>"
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
