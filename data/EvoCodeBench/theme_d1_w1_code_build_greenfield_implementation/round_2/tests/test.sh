#!/bin/bash
# Round 2 tests for jobforge: validate + list subcommands, plus regression
# of round-1 behaviors.
# Do not use set -e: we want all cases to run and be summarized.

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
# validate
# ============================================================

cat >"$SCRATCH/valid.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]}
]}
JSON
out=$(jobforge validate --spec "$SCRATCH/valid.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "0" ] && [ -z "$out" ] && [ -z "$err" ]; then
    record_pass "validate_valid_silent"
else
    record_fail "validate_valid_silent" "code=$code stdout=<<<$out>>> stderr=<<<$err>>>"
fi

cat >"$SCRATCH/cycle.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true","deps":["b"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
out=$(jobforge validate --spec "$SCRATCH/cycle.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "validate_cycle_error"
else
    record_fail "validate_cycle_error" "code=$code stdout=<<<$out>>> stderr=<<<$err>>>"
fi

out=$(jobforge validate --spec "$SCRATCH/nope.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && printf '%s' "$err" | grep -q '^error: spec_not_found: cannot read spec:'; then
    record_pass "validate_missing_spec"
else
    record_fail "validate_missing_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge validate 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "validate_missing_flag"
else
    record_fail "validate_missing_flag" "code=$code err=<<<$err>>>"
fi

out=$(jobforge validate --spec "$SCRATCH/valid.json" --format json 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "validate_extra_flag"
else
    record_fail "validate_extra_flag" "code=$code err=<<<$err>>>"
fi

out=$(jobforge validate --spec "$SCRATCH/valid.json" extra 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ -n "$err" ]; then
    record_pass "validate_positional"
else
    record_fail "validate_positional" "code=$code err=<<<$err>>>"
fi

cat >"$SCRATCH/empty.json" <<'JSON'
{"jobs":[]}
JSON
out=$(jobforge validate --spec "$SCRATCH/empty.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "0" ] && [ -z "$out" ] && [ -z "$err" ]; then
    record_pass "validate_empty_ok"
else
    record_fail "validate_empty_ok" "code=$code"
fi

# ============================================================
# list
# ============================================================

cat >"$SCRATCH/dag.json" <<'JSON'
{"jobs":[
  {"name":"b","command":"echo b","deps":["a"],"env":{"Z":"1","A":"2"}},
  {"name":"a","command":"echo a","workdir":"/tmp"},
  {"name":"c","command":"echo c","deps":["b","a"]}
]}
JSON
got=$(jobforge list --spec "$SCRATCH/dag.json" 2>/tmp/err)
code=$?
expected=$(printf 'a\tlevel=0\tworkdir=/tmp\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=A=2,Z=1\nc\tlevel=2\tworkdir=/app\tdeps=b,a\tenv=')
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "list_text_ordering"
else
    record_fail "list_text_ordering" "code=$code got=<<<$got>>>"
fi

cat >"$SCRATCH/deps_order.json" <<'JSON'
{"jobs":[
  {"name":"m","command":"true"},
  {"name":"k","command":"true"},
  {"name":"z","command":"true","deps":["m","k"]}
]}
JSON
got=$(jobforge list --spec "$SCRATCH/deps_order.json" 2>/tmp/err)
if printf '%s\n' "$got" | grep -qP '^z\tlevel=1\tworkdir=/app\tdeps=m,k\tenv=$'; then
    record_pass "list_text_deps_spec_order"
else
    record_fail "list_text_deps_spec_order" "got=<<<$got>>>"
fi

cat >"$SCRATCH/wd.json" <<'JSON'
{"jobs":[{"name":"x","command":"true"}]}
JSON
got=$(jobforge list --spec "$SCRATCH/wd.json" 2>/tmp/err)
expected=$(printf 'x\tlevel=0\tworkdir=/app\tdeps=\tenv=')
if [ "$got" = "$expected" ]; then
    record_pass "list_text_default_workdir"
else
    record_fail "list_text_default_workdir" "got=<<<$got>>>"
fi

jobforge list --spec "$SCRATCH/dag.json" --format json > "$SCRATCH/list.json" 2>/tmp/err
code=$?
if [ "$code" != "0" ]; then
    record_fail "list_json_exit" "code=$code stderr=$(cat /tmp/err)"
else
    last=$(tail -c 1 "$SCRATCH/list.json" | od -An -tx1 | tr -d ' ')
    lines=$(wc -l < "$SCRATCH/list.json")
    if [ "$last" = "0a" ] && [ "$lines" = "1" ]; then
        record_pass "list_json_exit"
    else
        record_fail "list_json_exit" "last=$last lines=$lines"
    fi
fi

order=$(python3 -c '
import json,sys
with open(sys.argv[1]) as f: data=f.read()
d=json.loads(data, object_pairs_hook=lambda pairs: pairs)
top_keys=",".join(k for k,_ in d)
top=dict(d)
jobs=top["jobs"]
rows=[",".join(k for k,_ in job) for job in jobs]
print(top_keys+"|"+";".join(rows))
' "$SCRATCH/list.json")
expected_job_keys="name,level,workdir,deps,env,command"
expected_full="spec_path,count,jobs|$expected_job_keys;$expected_job_keys;$expected_job_keys"
if [ "$order" = "$expected_full" ]; then
    record_pass "list_json_key_order"
else
    record_fail "list_json_key_order" "order=$order"
fi

# --- list: json top-level count matches ---
cnt=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["count"])' "$SCRATCH/list.json")
if [ "$cnt" = "3" ]; then
    record_pass "list_json_count_field"
else
    record_fail "list_json_count_field" "cnt=$cnt"
fi

# --- list: json spec_path echoes --spec verbatim (not canonicalized) ---
spec_got=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["spec_path"])' "$SCRATCH/list.json")
if [ "$spec_got" = "$SCRATCH/dag.json" ]; then
    record_pass "list_json_spec_path_verbatim"
else
    record_fail "list_json_spec_path_verbatim" "spec_got=<<<$spec_got>>> wanted=<<<$SCRATCH/dag.json>>>"
fi

# --- list: json spec_path passes a relative path verbatim ---
(cd "$SCRATCH" && jobforge list --spec ./dag.json --format json > list_rel.json 2>/tmp/err)
sp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["spec_path"])' "$SCRATCH/list_rel.json")
if [ "$sp" = "./dag.json" ]; then
    record_pass "list_json_spec_path_relative"
else
    record_fail "list_json_spec_path_relative" "sp=$sp"
fi

# --- list: json level values match plan levels (integer, not string) ---
lvls=$(python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
pairs=[(j["name"], j["level"], type(j["level"]).__name__) for j in d["jobs"]]
print(";".join(f"{n}:{l}:{t}" for n,l,t in pairs))' "$SCRATCH/list.json")
if [ "$lvls" = "a:0:int;b:1:int;c:2:int" ]; then
    record_pass "list_json_level_integer"
else
    record_fail "list_json_level_integer" "lvls=$lvls"
fi

envkeys=$(python3 -c '
import json,sys
d=json.loads(open(sys.argv[1]).read(), object_pairs_hook=lambda p: p)
top=dict(d)
for job in top["jobs"]:
    job_d=dict(job)
    if job_d["name"]=="b":
        print(",".join(k for k,_ in job_d["env"]))
        break
' "$SCRATCH/list.json")
if [ "$envkeys" = "A,Z" ]; then
    record_pass "list_json_env_sorted"
else
    record_fail "list_json_env_sorted" "envkeys=$envkeys"
fi

jobforge list --spec "$SCRATCH/empty.json" --format json > "$SCRATCH/empty_list.json" 2>/tmp/err
code=$?
got=$(python3 -c 'import sys; print(open(sys.argv[1], "r", encoding="utf-8").read().rstrip("\n"), end="")' "$SCRATCH/empty_list.json")
last=$(tail -c 1 "$SCRATCH/empty_list.json" | od -An -tx1 | tr -d ' ')
lines=$(wc -l < "$SCRATCH/empty_list.json")
expected="{\"spec_path\":\"$SCRATCH/empty.json\",\"count\":0,\"jobs\":[]}"
if [ "$code" = "0" ] && [ "$got" = "$expected" ] && [ "$last" = "0a" ] && [ "$lines" = "1" ]; then
    record_pass "list_json_empty"
else
    record_fail "list_json_empty" "code=$code got=<<<$got>>> last=$last lines=$lines"
fi

bytes=$(jobforge list --spec "$SCRATCH/empty.json" 2>/dev/null | wc -c)
code=$?
if [ "$code" = "0" ] && [ "$bytes" = "0" ]; then
    record_pass "list_text_empty_zero_bytes"
else
    record_fail "list_text_empty_zero_bytes" "bytes=$bytes code=$code"
fi

out=$(jobforge list --spec "$SCRATCH/cycle.json" 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "list_invalid_spec"
else
    record_fail "list_invalid_spec" "code=$code err=<<<$err>>>"
fi

out=$(jobforge list --spec "$SCRATCH/valid.json" --format xml 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: bad --format" ]; then
    record_pass "list_bad_format"
else
    record_fail "list_bad_format" "code=$code err=<<<$err>>>"
fi

# --- list: text env value with commas/equals/spaces is verbatim ---
cat >"$SCRATCH/weird_env.json" <<'JSON'
{"jobs":[{"name":"w","command":"true","env":{"K":"v1,v2=3 four"}}]}
JSON
got=$(jobforge list --spec "$SCRATCH/weird_env.json" 2>/tmp/err)
expected=$(printf 'w\tlevel=0\tworkdir=/app\tdeps=\tenv=K=v1,v2=3 four')
if [ "$got" = "$expected" ]; then
    record_pass "list_text_env_value_verbatim"
else
    record_fail "list_text_env_value_verbatim" "got=<<<$got>>>"
fi

cat >"$SCRATCH/utf.json" <<'JSON'
{"jobs":[{"name":"u","command":"echo <a&b/c>","env":{"HI":"你好"}}]}
JSON
jobforge list --spec "$SCRATCH/utf.json" --format json > "$SCRATCH/utf.out.json" 2>/tmp/err
if grep -q '你好' "$SCRATCH/utf.out.json" \
    && grep -q '<a&b/c>' "$SCRATCH/utf.out.json" \
    && ! grep -q '\\u003c' "$SCRATCH/utf.out.json" \
    && ! grep -q '\\u4f60' "$SCRATCH/utf.out.json" \
    && ! grep -q '\\/' "$SCRATCH/utf.out.json"; then
    record_pass "list_json_utf8_verbatim"
else
    record_fail "list_json_utf8_verbatim" "$(cat "$SCRATCH/utf.out.json")"
fi

# --- list: --only single job, includes transitive deps, keeps full-spec level ---
# Spec with a 4-node DAG:   a -> b -> d,  a -> c -> d
cat >"$SCRATCH/only.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"true"},
  {"name":"b","command":"true","deps":["a"]},
  {"name":"c","command":"true","deps":["a"]},
  {"name":"d","command":"true","deps":["b","c"]}
]}
JSON
got=$(jobforge list --spec "$SCRATCH/only.json" --only d 2>/tmp/err)
code=$?
expected=$(printf 'a\tlevel=0\tworkdir=/app\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=\nc\tlevel=1\tworkdir=/app\tdeps=a\tenv=\nd\tlevel=2\tworkdir=/app\tdeps=b,c\tenv=')
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "list_only_transitive"
else
    record_fail "list_only_transitive" "code=$code got=<<<$got>>>"
fi

# --- list: --only with multiple comma-sep names, with one being a leaf ---
got=$(jobforge list --spec "$SCRATCH/only.json" --only b,c 2>/tmp/err)
expected=$(printf 'a\tlevel=0\tworkdir=/app\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=\nc\tlevel=1\tworkdir=/app\tdeps=a\tenv=')
if [ "$got" = "$expected" ]; then
    record_pass "list_only_multi"
else
    record_fail "list_only_multi" "got=<<<$got>>>"
fi

# --- list: --only preserves full-spec level numbers (not re-numbered) ---
# If we --only d, level of d must still be 2 (not 0 as it would be if we re-ran
# Kahn over the subset).
got=$(jobforge list --spec "$SCRATCH/only.json" --only d --format json 2>/tmp/err)
level_d=$(python3 -c '
import json,sys
d=json.loads(sys.argv[1])
for j in d["jobs"]:
    if j["name"]=="d":
        print(j["level"]); break' "$got")
if [ "$level_d" = "2" ]; then
    record_pass "list_only_preserves_level"
else
    record_fail "list_only_preserves_level" "level_d=$level_d"
fi

# --- list: --only unknown name => unknown_dep in --only ---
out=$(jobforge list --spec "$SCRATCH/only.json" --only foo 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: unknown_dep: unknown dep in --only: foo" ]; then
    record_pass "list_only_unknown"
else
    record_fail "list_only_unknown" "code=$code err=<<<$err>>>"
fi

# --- list: --only duplicate names ignored ---
got=$(jobforge list --spec "$SCRATCH/only.json" --only b,b,b 2>/tmp/err)
expected=$(printf 'a\tlevel=0\tworkdir=/app\tdeps=\tenv=\nb\tlevel=1\tworkdir=/app\tdeps=a\tenv=')
if [ "$got" = "$expected" ]; then
    record_pass "list_only_dedup"
else
    record_fail "list_only_dedup" "got=<<<$got>>>"
fi

# --- list: --only on invalid spec still reports the validation error ---
out=$(jobforge list --spec "$SCRATCH/cycle.json" --only a 2>/tmp/err)
code=$?
err=$(cat /tmp/err)
if [ "$code" = "2" ] && [ -z "$out" ] && [ "$err" = "error: cycle: a -> b -> a" ]; then
    record_pass "list_only_invalid_spec_wins"
else
    record_fail "list_only_invalid_spec_wins" "code=$code err=<<<$err>>>"
fi

# ============================================================
# regression: round-1 behavior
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
code=$?
expected='level 0: Apple, Zebra, apple'
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "regression_case_sensitive_sort"
else
    record_fail "regression_case_sensitive_sort" "code=$code got=<<<$got>>>"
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
