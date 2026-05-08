#!/bin/bash
# Round 9 tests for jobforge impact subcommand
# (transitive descendants in level-major byte-wise order).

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

cat >"$SCRATCH/tree.json" <<'JSON'
{"jobs":[
  {"name":"root","command":"true"},
  {"name":"b","command":"true","deps":["root"]},
  {"name":"c","command":"true","deps":["root"]},
  {"name":"leaf_b","command":"true","deps":["b"]},
  {"name":"leaf_c","command":"true","deps":["c"]}
]}
JSON

cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON

# ---------- impact text ----------

# isolated single job: no descendants
got=$(jobforge impact --spec "$SCRATCH/single.json" --job x 2>/tmp/err)
bytes=$(jobforge impact --spec "$SCRATCH/single.json" --job x 2>/dev/null | wc -c)
if [ -z "$got" ] && [ "$bytes" = "0" ]; then
    record_pass "impact_text_sink_empty"
else
    record_fail "impact_text_sink_empty" "got=<<<$got>>> bytes=$bytes"
fi

jobforge impact --spec "$SCRATCH/single.json" --job x >"$SCRATCH/impact-sink.txt" 2>"$SCRATCH/impact-sink.err"
sink_text_bytes=$(wc -c <"$SCRATCH/impact-sink.txt" | tr -d ' ')
sink_text_err_bytes=$(wc -c <"$SCRATCH/impact-sink.err" | tr -d ' ')
if [ "$sink_text_bytes" = "0" ] && [ "$sink_text_err_bytes" = "0" ]; then
    record_pass "impact_text_sink_exact"
else
    record_fail "impact_text_sink_exact" "bytes=$sink_text_bytes err_bytes=$sink_text_err_bytes"
fi

# chain root a -> [b, c]
got=$(jobforge impact --spec "$SCRATCH/chain.json" --job a 2>/tmp/err)
expected=$'b\nc'
if [ "$got" = "$expected" ]; then
    record_pass "impact_text_chain_root"
else
    record_fail "impact_text_chain_root" "got=<<<$got>>>"
fi

jobforge impact --spec "$SCRATCH/chain.json" --job a >"$SCRATCH/impact-chain.txt" 2>"$SCRATCH/impact-chain.err"
chain_text=$(tr -d '\n' <"$SCRATCH/impact-chain.txt")
chain_text_tail=$(tail -c 1 "$SCRATCH/impact-chain.txt" | od -An -tx1 | tr -d ' \n')
chain_text_lines=$(wc -l <"$SCRATCH/impact-chain.txt" | tr -d ' ')
chain_text_err_bytes=$(wc -c <"$SCRATCH/impact-chain.err" | tr -d ' ')
if [ "$chain_text" = "bc" ] && [ "$chain_text_tail" = "0a" ] && [ "$chain_text_lines" = "2" ] && [ "$chain_text_err_bytes" = "0" ]; then
    record_pass "impact_text_chain_exact"
else
    record_fail "impact_text_chain_exact" "text=<<<$chain_text>>> tail=$chain_text_tail lines=$chain_text_lines err_bytes=$chain_text_err_bytes"
fi

# chain middle b -> [c]
got=$(jobforge impact --spec "$SCRATCH/chain.json" --job b 2>/tmp/err)
if [ "$got" = "c" ]; then
    record_pass "impact_text_chain_mid"
else
    record_fail "impact_text_chain_mid" "got=<<<$got>>>"
fi

# chain sink c -> (empty)
got=$(jobforge impact --spec "$SCRATCH/chain.json" --job c 2>/tmp/err)
bytes=$(jobforge impact --spec "$SCRATCH/chain.json" --job c 2>/dev/null | wc -c)
if [ -z "$got" ] && [ "$bytes" = "0" ]; then
    record_pass "impact_text_chain_sink_empty"
else
    record_fail "impact_text_chain_sink_empty" "got=<<<$got>>> bytes=$bytes"
fi

# diamond root a -> {b, c, d} walk order
got=$(jobforge impact --spec "$SCRATCH/diamond.json" --job a 2>/tmp/err)
expected=$'b\nc\nd'
if [ "$got" = "$expected" ]; then
    record_pass "impact_text_diamond_root"
else
    record_fail "impact_text_diamond_root" "got=<<<$got>>>"
fi

# diamond b -> {d}
got=$(jobforge impact --spec "$SCRATCH/diamond.json" --job b 2>/tmp/err)
if [ "$got" = "d" ]; then
    record_pass "impact_text_diamond_b"
else
    record_fail "impact_text_diamond_b" "got=<<<$got>>>"
fi

# tree root -> {b, c, leaf_b, leaf_c} walk order = b, c, leaf_b, leaf_c
got=$(jobforge impact --spec "$SCRATCH/tree.json" --job root 2>/tmp/err)
expected=$'b\nc\nleaf_b\nleaf_c'
if [ "$got" = "$expected" ]; then
    record_pass "impact_text_tree_root"
else
    record_fail "impact_text_tree_root" "got=<<<$got>>>"
fi

# tree b -> {leaf_b}
got=$(jobforge impact --spec "$SCRATCH/tree.json" --job b 2>/tmp/err)
if [ "$got" = "leaf_b" ]; then
    record_pass "impact_text_tree_b"
else
    record_fail "impact_text_tree_b" "got=<<<$got>>>"
fi

# ---------- impact json ----------

# chain root
got=$(jobforge impact --spec "$SCRATCH/chain.json" --job a --format json 2>/tmp/err)
if [ "$got" = '["b","c"]' ]; then
    record_pass "impact_json_chain_root"
else
    record_fail "impact_json_chain_root" "got=<<<$got>>>"
fi

# chain sink: []
got=$(jobforge impact --spec "$SCRATCH/chain.json" --job c --format json 2>/tmp/err)
if [ "$got" = '[]' ]; then
    record_pass "impact_json_sink_empty"
else
    record_fail "impact_json_sink_empty" "got=<<<$got>>>"
fi

jobforge impact --spec "$SCRATCH/chain.json" --job c --format json >"$SCRATCH/impact-sink.json" 2>"$SCRATCH/impact-sink-json.err"
sink_json=$(tr -d '\n' <"$SCRATCH/impact-sink.json")
sink_json_tail=$(tail -c 1 "$SCRATCH/impact-sink.json" | od -An -tx1 | tr -d ' \n')
sink_json_lines=$(wc -l <"$SCRATCH/impact-sink.json" | tr -d ' ')
sink_json_err_bytes=$(wc -c <"$SCRATCH/impact-sink-json.err" | tr -d ' ')
if [ "$sink_json" = '[]' ] && [ "$sink_json_tail" = "0a" ] && [ "$sink_json_lines" = "1" ] && [ "$sink_json_err_bytes" = "0" ]; then
    record_pass "impact_json_sink_exact"
else
    record_fail "impact_json_sink_exact" "json=<<<$sink_json>>> tail=$sink_json_tail lines=$sink_json_lines err_bytes=$sink_json_err_bytes"
fi

# diamond root
got=$(jobforge impact --spec "$SCRATCH/diamond.json" --job a --format json 2>/tmp/err)
if [ "$got" = '["b","c","d"]' ]; then
    record_pass "impact_json_diamond_root"
else
    record_fail "impact_json_diamond_root" "got=<<<$got>>>"
fi

# tree root
got=$(jobforge impact --spec "$SCRATCH/tree.json" --job root --format json 2>/tmp/err)
if [ "$got" = '["b","c","leaf_b","leaf_c"]' ]; then
    record_pass "impact_json_tree_root"
else
    record_fail "impact_json_tree_root" "got=<<<$got>>>"
fi

# trailing newline byte check: "b\nc\n" for chain a = 4 bytes
bytes=$(jobforge impact --spec "$SCRATCH/chain.json" --job a 2>/dev/null | wc -c)
if [ "$bytes" = "4" ]; then
    record_pass "impact_text_bytes"
else
    record_fail "impact_text_bytes" "bytes=$bytes"
fi

# JSON trailing newline (hex "]\n" = 5d0a)
hex_tail=$(jobforge impact --spec "$SCRATCH/chain.json" --job a --format json 2>/dev/null | tail -c 2 | od -An -tx1 | tr -d ' \n')
if [ "$hex_tail" = "5d0a" ]; then
    record_pass "impact_json_trailing_newline"
else
    record_fail "impact_json_trailing_newline" "hex=$hex_tail"
fi

# Empty JSON []\n byte count = 3
bytes=$(jobforge impact --spec "$SCRATCH/chain.json" --job c --format json 2>/dev/null | wc -c)
if [ "$bytes" = "3" ]; then
    record_pass "impact_json_empty_bytes"
else
    record_fail "impact_json_empty_bytes" "bytes=$bytes"
fi

# ---------- impact errors ----------

out=$(jobforge impact --job a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "impact_missing_spec"
else
    record_fail "impact_missing_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: --job required" ]; then
    record_pass "impact_missing_job"
else
    record_fail "impact_missing_job" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/chain.json" --job zzz 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: unknown_job: zzz" ]; then
    record_pass "impact_unknown_job"
else
    record_fail "impact_unknown_job" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/chain.json" --job b --format xml 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "impact_bad_format"
else
    record_fail "impact_bad_format" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/chain.json" --job b --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "impact_rejects_only"
else
    record_fail "impact_rejects_only" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/chain.json" --job b --bogus x 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "impact_rejects_unknown_flag"
else
    record_fail "impact_rejects_unknown_flag" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/chain.json" --job b extra 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "impact_rejects_positional"
else
    record_fail "impact_rejects_positional" "code=$code err=<<<$err>>>"
fi

out=$(jobforge impact --spec "$SCRATCH/cycle.json" --job a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "impact_cycle"
else
    record_fail "impact_cycle" "code=$code err=<<<$err>>>"
fi

# ---------- regressions ----------

# plan text (round 8 format)
got=$(jobforge plan --spec "$SCRATCH/chain.json" 2>/tmp/err | head -1)
if [ "$got" = "L0 [a]" ]; then
    record_pass "regression_plan_text"
else
    record_fail "regression_plan_text" "got=<<<$got>>>"
fi

# ancestors (round 8)
got=$(jobforge ancestors --spec "$SCRATCH/chain.json" --job c 2>/tmp/err)
expected=$'a\nb'
if [ "$got" = "$expected" ]; then
    record_pass "regression_ancestors"
else
    record_fail "regression_ancestors" "got=<<<$got>>>"
fi

# critical (round 7)
got=$(jobforge critical --spec "$SCRATCH/chain.json" 2>/tmp/err | head -1)
if [ "$got" = "length=3" ]; then
    record_pass "regression_critical"
else
    record_fail "regression_critical" "got=<<<$got>>>"
fi

# schedule (round 6)
got=$(jobforge schedule --spec "$SCRATCH/chain.json" --workers 1 2>/tmp/err | head -1)
if [ "$got" = "makespan=3" ]; then
    record_pass "regression_schedule"
else
    record_fail "regression_schedule" "got=<<<$got>>>"
fi

# diff (round 5)
got=$(jobforge diff --old "$SCRATCH/chain.json" --new "$SCRATCH/chain.json" 2>/tmp/err)
code=$?
if [ "$code" = "0" ] && [ -z "$got" ]; then
    record_pass "regression_diff"
else
    record_fail "regression_diff" "code=$code out=<<<$got>>>"
fi

# hash (round 4)
got=$(jobforge hash --spec "$SCRATCH/chain.json" 2>/tmp/err)
if [[ "$got" =~ ^[0-9a-f]{12}$ ]]; then
    record_pass "regression_hash"
else
    record_fail "regression_hash" "got=<<<$got>>>"
fi

# list (round 2)
got=$(jobforge list --spec "$SCRATCH/chain.json" 2>/tmp/err | head -1 | awk '{print $1}')
if [ "$got" = "a" ]; then
    record_pass "regression_list"
else
    record_fail "regression_list" "got=<<<$got>>>"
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
