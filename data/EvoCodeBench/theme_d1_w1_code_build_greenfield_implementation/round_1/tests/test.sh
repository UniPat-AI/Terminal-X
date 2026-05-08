#!/bin/bash
# Round 1 tests for jobforge.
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

# Helper to write a spec file.
write_spec() {
    local path="$1"; shift
    cat >"$path"
}

run_case() {
    # $1=name $2=expected_stdout_file $3=expected_exit $4=cmd...
    local name="$1"; shift
    local expected_stdout="$1"; shift
    local expected_exit="$1"; shift
    local out
    out=$("$@" 2>/tmp/stderr.txt)
    local code=$?
    if [ "$code" != "$expected_exit" ]; then
        record_fail "$name" "exit code $code != $expected_exit (stderr: $(cat /tmp/stderr.txt | head -c 400))"
        return
    fi
    if [ -n "$expected_stdout" ]; then
        if [ "$out" != "$(cat "$expected_stdout")" ]; then
            record_fail "$name" "stdout mismatch. got: $(printf '%s' "$out" | head -c 400) | expected: $(cat "$expected_stdout" | head -c 400)"
            return
        fi
    fi
    record_pass "$name"
}

# ===================== plan: basic chain =====================
cat >"$SCRATCH/s1.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"echo b","deps":["a"]},
  {"name":"c","command":"echo c","deps":["b"]}
]}
JSON
expected=$'level 0: a\nlevel 1: b\nlevel 2: c'
got=$(jobforge plan --spec "$SCRATCH/s1.json" 2>/tmp/e)
code=$?
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "plan_text_chain"
else
    record_fail "plan_text_chain" "exit=$code got=<<<$got>>> expected=<<<$expected>>>"
fi

# ===================== plan: diamond =====================
cat >"$SCRATCH/s2.json" <<'JSON'
{"jobs":[
  {"name":"top","command":"true"},
  {"name":"left","command":"true","deps":["top"]},
  {"name":"right","command":"true","deps":["top"]},
  {"name":"bot","command":"true","deps":["left","right"]}
]}
JSON
expected=$'level 0: top\nlevel 1: left, right\nlevel 2: bot'
got=$(jobforge plan --spec "$SCRATCH/s2.json" 2>/tmp/e)
code=$?
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "plan_text_diamond"
else
    record_fail "plan_text_diamond" "exit=$code got=<<<$got>>>"
fi

# ===================== plan: json format =====================
got=$(jobforge plan --spec "$SCRATCH/s2.json" --format json 2>/tmp/e)
code=$?
expected='{"levels":[["top"],["left","right"],["bot"]]}'
if [ "$code" = "0" ] && [ "$got" = "$expected" ]; then
    record_pass "plan_json_diamond"
else
    record_fail "plan_json_diamond" "exit=$code got=<<<$got>>>"
fi

# ===================== plan: lexicographic within level =====================
cat >"$SCRATCH/s3.json" <<'JSON'
{"jobs":[
  {"name":"zeta","command":"true"},
  {"name":"alpha","command":"true"},
  {"name":"mike","command":"true"}
]}
JSON
got=$(jobforge plan --spec "$SCRATCH/s3.json" --format json 2>/tmp/e)
expected='{"levels":[["alpha","mike","zeta"]]}'
if [ "$got" = "$expected" ]; then
    record_pass "plan_lex_sort"
else
    record_fail "plan_lex_sort" "got=<<<$got>>>"
fi

# ===================== plan: empty spec =====================
cat >"$SCRATCH/empty.json" <<'JSON'
{"jobs":[]}
JSON
got=$(jobforge plan --spec "$SCRATCH/empty.json" 2>/tmp/e)
code=$?
if [ "$code" = "0" ] && [ -z "$got" ]; then
    record_pass "plan_empty_text"
else
    record_fail "plan_empty_text" "exit=$code got=<<<$got>>>"
fi
got=$(jobforge plan --spec "$SCRATCH/empty.json" --format json 2>/tmp/e)
if [ "$got" = '{"levels":[]}' ]; then
    record_pass "plan_empty_json"
else
    record_fail "plan_empty_json" "got=<<<$got>>>"
fi

# ===================== run: simple success =====================
cat >"$SCRATCH/run1.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo hello-a"},
  {"name":"b","command":"echo hello-b","deps":["a"]}
]}
JSON
jobforge run --spec "$SCRATCH/run1.json" --results "$SCRATCH/r1.json" >/tmp/o 2>/tmp/e
code=$?
if [ "$code" = "0" ] && [ ! -s /tmp/o ] && [ ! -s /tmp/e ]; then
    record_pass "run_silent_and_zero"
else
    record_fail "run_silent_and_zero" "exit=$code stdout=<<<$(cat /tmp/o)>>> stderr=<<<$(cat /tmp/e)>>>"
fi

# results file checks
if [ -f "$SCRATCH/r1.json" ]; then
    got_of=$(jq -r '.on_failure' "$SCRATCH/r1.json")
    got_count=$(jq '.jobs | length' "$SCRATCH/r1.json")
    got_a_status=$(jq -r '.jobs[0].status' "$SCRATCH/r1.json")
    got_a_name=$(jq -r '.jobs[0].name' "$SCRATCH/r1.json")
    got_a_stdout=$(jq -r '.jobs[0].stdout' "$SCRATCH/r1.json")
    got_a_exit=$(jq -r '.jobs[0].exit_code' "$SCRATCH/r1.json")
    got_b_status=$(jq -r '.jobs[1].status' "$SCRATCH/r1.json")
    if [ "$got_of" = "stop" ] && [ "$got_count" = "2" ] && [ "$got_a_name" = "a" ] \
       && [ "$got_a_status" = "ok" ] && [ "$got_a_exit" = "0" ] \
       && [ "$got_a_stdout" = "hello-a" ] && [ "$got_b_status" = "ok" ]; then
        record_pass "run_results_basic"
    else
        record_fail "run_results_basic" "of=$got_of cnt=$got_count a_name=$got_a_name a_status=$got_a_status a_exit=$got_a_exit a_stdout=$got_a_stdout b_status=$got_b_status"
    fi
else
    record_fail "run_results_basic" "no results file"
fi

# ===================== run: per-job env overrides + jobforge vars =====================
cat >"$SCRATCH/env.json" <<'JSON'
{"jobs":[
  {"name":"envcheck","command":"echo FOO=$FOO BAR=$BAR NAME=$JOBFORGE_JOB_NAME WD=$JOBFORGE_JOB_WORKDIR","env":{"FOO":"overridden","BAR":"from-job"},"workdir":"/tmp"}
]}
JSON
FOO=parent jobforge run --spec "$SCRATCH/env.json" --results "$SCRATCH/env.out.json" >/dev/null 2>&1
code=$?
if [ "$code" = "0" ]; then
    line=$(jq -r '.jobs[0].stdout' "$SCRATCH/env.out.json")
    if [ "$line" = "FOO=overridden BAR=from-job NAME=envcheck WD=/tmp" ]; then
        record_pass "run_env_override"
    else
        record_fail "run_env_override" "got: $line"
    fi
else
    record_fail "run_env_override" "exit=$code"
fi

# ===================== run: on-failure stop =====================
cat >"$SCRATCH/fs.json" <<'JSON'
{"jobs":[
  {"name":"a","command":"echo a"},
  {"name":"b","command":"exit 7"},
  {"name":"c","command":"echo c","deps":["b"]},
  {"name":"d","command":"echo d"}
]}
JSON
jobforge run --spec "$SCRATCH/fs.json" --results "$SCRATCH/fs.out.json" >/dev/null 2>&1
code=$?
if [ "$code" = "1" ] && [ -f "$SCRATCH/fs.out.json" ]; then
    a_status=$(jq -r '.jobs[] | select(.name=="a") | .status' "$SCRATCH/fs.out.json")
    b_status=$(jq -r '.jobs[] | select(.name=="b") | .status' "$SCRATCH/fs.out.json")
    b_exit=$(jq -r '.jobs[] | select(.name=="b") | .exit_code' "$SCRATCH/fs.out.json")
    c_status=$(jq -r '.jobs[] | select(.name=="c") | .status' "$SCRATCH/fs.out.json")
    c_exit=$(jq -r '.jobs[] | select(.name=="c") | .exit_code' "$SCRATCH/fs.out.json")
    d_status=$(jq -r '.jobs[] | select(.name=="d") | .status' "$SCRATCH/fs.out.json")
    if [ "$a_status" = "ok" ] && [ "$b_status" = "failed" ] && [ "$b_exit" = "7" ] \
       && [ "$c_status" = "skipped" ] && [ "$c_exit" = "-1" ] && [ "$d_status" = "skipped" ]; then
        record_pass "run_on_failure_stop"
    else
        record_fail "run_on_failure_stop" "a=$a_status b=$b_status(ec=$b_exit) c=$c_status(ec=$c_exit) d=$d_status"
    fi
else
    record_fail "run_on_failure_stop" "exit=$code"
fi

# ===================== run: on-failure continue =====================
jobforge run --spec "$SCRATCH/fs.json" --on-failure continue --results "$SCRATCH/fc.out.json" >/dev/null 2>&1
code=$?
if [ "$code" = "1" ] && [ -f "$SCRATCH/fc.out.json" ]; then
    a_status=$(jq -r '.jobs[] | select(.name=="a") | .status' "$SCRATCH/fc.out.json")
    b_status=$(jq -r '.jobs[] | select(.name=="b") | .status' "$SCRATCH/fc.out.json")
    c_status=$(jq -r '.jobs[] | select(.name=="c") | .status' "$SCRATCH/fc.out.json")
    d_status=$(jq -r '.jobs[] | select(.name=="d") | .status' "$SCRATCH/fc.out.json")
    of=$(jq -r '.on_failure' "$SCRATCH/fc.out.json")
    if [ "$of" = "continue" ] && [ "$a_status" = "ok" ] && [ "$b_status" = "failed" ] \
       && [ "$c_status" = "skipped" ] && [ "$d_status" = "ok" ]; then
        record_pass "run_on_failure_continue"
    else
        record_fail "run_on_failure_continue" "of=$of a=$a_status b=$b_status c=$c_status d=$d_status"
    fi
else
    record_fail "run_on_failure_continue" "exit=$code"
fi

# ===================== run: captures stdout and stderr separately =====================
cat >"$SCRATCH/cap.json" <<'JSON'
{"jobs":[
  {"name":"j","command":"echo to-stdout; echo to-stderr >&2"}
]}
JSON
jobforge run --spec "$SCRATCH/cap.json" --results "$SCRATCH/cap.out.json" >/dev/null 2>&1
so=$(jq -r '.jobs[0].stdout' "$SCRATCH/cap.out.json")
se=$(jq -r '.jobs[0].stderr' "$SCRATCH/cap.out.json")
if [ "$so" = "to-stdout" ] && [ "$se" = "to-stderr" ]; then
    record_pass "run_stream_capture"
else
    record_fail "run_stream_capture" "stdout=$so stderr=$se"
fi

# ===================== run: results order matches level+lex order =====================
cat >"$SCRATCH/ord.json" <<'JSON'
{"jobs":[
  {"name":"zoo","command":"true"},
  {"name":"alpha","command":"true"},
  {"name":"beta","command":"true","deps":["alpha","zoo"]}
]}
JSON
jobforge run --spec "$SCRATCH/ord.json" --results "$SCRATCH/ord.out.json" >/dev/null 2>&1
order=$(jq -r '[.jobs[].name] | @csv' "$SCRATCH/ord.out.json")
if [ "$order" = '"alpha","zoo","beta"' ]; then
    record_pass "run_order_determinism"
else
    record_fail "run_order_determinism" "order=$order"
fi

# ===================== error: missing file =====================
jobforge plan --spec "$SCRATCH/doesnotexist.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [ ! -s /tmp/o ] && [[ "$err" == "error: spec_not_found:"* ]] \
   && [[ "$err" == *"$SCRATCH/doesnotexist.json"* ]]; then
    record_pass "err_spec_not_found"
else
    record_fail "err_spec_not_found" "exit=$code err=$err"
fi

# ===================== error: malformed json =====================
echo "not json at all" >"$SCRATCH/bad.json"
jobforge plan --spec "$SCRATCH/bad.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [ ! -s /tmp/o ] && [[ "$err" == "error: spec_parse:"* ]]; then
    record_pass "err_spec_parse_malformed"
else
    record_fail "err_spec_parse_malformed" "exit=$code err=$err"
fi

# ===================== error: top-level not object =====================
echo "[1,2,3]" >"$SCRATCH/arr.json"
jobforge plan --spec "$SCRATCH/arr.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: spec_parse:"* ]]; then
    record_pass "err_spec_parse_not_object"
else
    record_fail "err_spec_parse_not_object" "exit=$code err=$err"
fi

# ===================== error: jobs wrong type =====================
cat >"$SCRATCH/wt.json" <<'JSON'
{"jobs":"not an array"}
JSON
jobforge plan --spec "$SCRATCH/wt.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: spec_parse:"* ]]; then
    record_pass "err_spec_parse_jobs_wrong_type"
else
    record_fail "err_spec_parse_jobs_wrong_type" "exit=$code err=$err"
fi

# ===================== error: unknown top-level field =====================
cat >"$SCRATCH/uf.json" <<'JSON'
{"jobs":[{"name":"a","command":"true"}],"extras":42}
JSON
jobforge plan --spec "$SCRATCH/uf.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: unknown_field: unknown field: extras"* ]]; then
    record_pass "err_unknown_field_top"
else
    record_fail "err_unknown_field_top" "exit=$code err=$err"
fi

# ===================== error: unknown field inside a job =====================
cat >"$SCRATCH/ufj.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","bogus":1}]}
JSON
jobforge plan --spec "$SCRATCH/ufj.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: unknown_field: unknown field: jobs[0].bogus"* ]]; then
    record_pass "err_unknown_field_job"
else
    record_fail "err_unknown_field_job" "exit=$code err=$err"
fi

# ===================== error: invalid name =====================
cat >"$SCRATCH/in.json" <<'JSON'
{"jobs":[{"name":"1bad","command":"true"}]}
JSON
jobforge plan --spec "$SCRATCH/in.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: invalid_name: invalid name: 1bad"* ]]; then
    record_pass "err_invalid_name"
else
    record_fail "err_invalid_name" "exit=$code err=$err"
fi

# ===================== error: duplicate name =====================
cat >"$SCRATCH/dup.json" <<'JSON'
{"jobs":[{"name":"a","command":"true"},{"name":"a","command":"true"}]}
JSON
jobforge plan --spec "$SCRATCH/dup.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: duplicate_name: duplicate name: a"* ]]; then
    record_pass "err_duplicate_name"
else
    record_fail "err_duplicate_name" "exit=$code err=$err"
fi

# ===================== error: invalid command =====================
cat >"$SCRATCH/ic.json" <<'JSON'
{"jobs":[{"name":"a","command":""}]}
JSON
jobforge plan --spec "$SCRATCH/ic.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: invalid_command: invalid command for a"* ]]; then
    record_pass "err_invalid_command"
else
    record_fail "err_invalid_command" "exit=$code err=$err"
fi

# ===================== error: unknown_dep =====================
cat >"$SCRATCH/ud.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","deps":["missing"]}]}
JSON
jobforge plan --spec "$SCRATCH/ud.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: unknown_dep: unknown dep in a: missing"* ]]; then
    record_pass "err_unknown_dep"
else
    record_fail "err_unknown_dep" "exit=$code err=$err"
fi

# ===================== error: self_dep =====================
cat >"$SCRATCH/sd.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","deps":["a"]}]}
JSON
jobforge plan --spec "$SCRATCH/sd.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: self_dep: self dep: a"* ]]; then
    record_pass "err_self_dep"
else
    record_fail "err_self_dep" "exit=$code err=$err"
fi

# ===================== error: cycle =====================
cat >"$SCRATCH/cyc.json" <<'JSON'
{"jobs":[
  {"name":"c","command":"true","deps":["b"]},
  {"name":"a","command":"true","deps":["c"]},
  {"name":"b","command":"true","deps":["a"]}
]}
JSON
jobforge plan --spec "$SCRATCH/cyc.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
# cycle involves {a,b,c}, smallest is a; path from a must close back to a.
# Following lex-smallest dep at each step: a->c->b->a.
if [ "$code" = "2" ] && [[ "$err" == "error: cycle: a -> c -> b -> a"* ]]; then
    record_pass "err_cycle"
else
    record_fail "err_cycle" "exit=$code err=<<<$err>>>"
fi

# ===================== error precedence: unknown_field before invalid_name =====================
cat >"$SCRATCH/prec1.json" <<'JSON'
{"jobs":[{"name":"1bad","command":"true","weird":1}]}
JSON
jobforge plan --spec "$SCRATCH/prec1.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: unknown_field: unknown field: jobs[0].weird"* ]]; then
    record_pass "err_precedence_unknown_field_over_invalid_name"
else
    record_fail "err_precedence_unknown_field_over_invalid_name" "err=$err"
fi

# ===================== error precedence: invalid_name before duplicate_name =====================
cat >"$SCRATCH/prec2.json" <<'JSON'
{"jobs":[{"name":"ok","command":"true"},{"name":"1bad","command":"true"},{"name":"ok","command":"true"}]}
JSON
jobforge plan --spec "$SCRATCH/prec2.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: invalid_name: invalid name: 1bad"* ]]; then
    record_pass "err_precedence_invalid_name_over_dup"
else
    record_fail "err_precedence_invalid_name_over_dup" "err=$err"
fi

# ===================== error: invalid_env_key =====================
cat >"$SCRATCH/iek.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","env":{"1BAD":"v"}}]}
JSON
jobforge plan --spec "$SCRATCH/iek.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: invalid_env_key: invalid env key in a: 1BAD"* ]]; then
    record_pass "err_invalid_env_key"
else
    record_fail "err_invalid_env_key" "exit=$code err=$err"
fi

# ===================== error: invalid_env_key picks sorted-first key =====================
cat >"$SCRATCH/iek2.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","env":{"ZOO":"v","1BAD":"v","MID":"v","0ALPHA":"v"}}]}
JSON
jobforge plan --spec "$SCRATCH/iek2.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
# Sorted keys: "0ALPHA","1BAD","MID","ZOO" — first invalid is "0ALPHA"
if [ "$code" = "2" ] && [[ "$err" == "error: invalid_env_key: invalid env key in a: 0ALPHA"* ]]; then
    record_pass "err_invalid_env_key_sorted"
else
    record_fail "err_invalid_env_key_sorted" "err=$err"
fi

# ===================== error: duplicate_dep =====================
cat >"$SCRATCH/dd.json" <<'JSON'
{"jobs":[
  {"name":"x","command":"true"},
  {"name":"y","command":"true"},
  {"name":"a","command":"true","deps":["x","y","x"]}
]}
JSON
jobforge plan --spec "$SCRATCH/dd.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: duplicate_dep: duplicate dep in a: x"* ]]; then
    record_pass "err_duplicate_dep"
else
    record_fail "err_duplicate_dep" "exit=$code err=$err"
fi

# ===================== error precedence: unknown_dep beats duplicate_dep =====================
cat >"$SCRATCH/ud_over_dd.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","deps":["missing","missing"]}]}
JSON
jobforge plan --spec "$SCRATCH/ud_over_dd.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: unknown_dep: unknown dep in a: missing"* ]]; then
    record_pass "err_precedence_unknown_dep_over_duplicate"
else
    record_fail "err_precedence_unknown_dep_over_duplicate" "err=$err"
fi

# ===================== error precedence: invalid_env_key beats unknown_dep =====================
cat >"$SCRATCH/iek_over_ud.json" <<'JSON'
{"jobs":[{"name":"a","command":"true","env":{"1BAD":"v"},"deps":["nope"]}]}
JSON
jobforge plan --spec "$SCRATCH/iek_over_ud.json" >/tmp/o 2>/tmp/e
code=$?
err=$(cat /tmp/e)
if [ "$code" = "2" ] && [[ "$err" == "error: invalid_env_key: invalid env key in a: 1BAD"* ]]; then
    record_pass "err_precedence_env_key_over_unknown_dep"
else
    record_fail "err_precedence_env_key_over_unknown_dep" "err=$err"
fi

# ===================== run: byte-level stdout preservation (no trailing newline) =====================
cat >"$SCRATCH/bytes_notrail.json" <<'JSON'
{"jobs":[{"name":"a","command":"printf abc"}]}
JSON
jobforge run --spec "$SCRATCH/bytes_notrail.json" --results "$SCRATCH/bytes_notrail.out.json" >/dev/null 2>&1
so=$(jq -r '.jobs[0].stdout' "$SCRATCH/bytes_notrail.out.json")
if [ "$so" = "abc" ] && [ "$(printf '%s' "$so" | wc -c)" = "3" ]; then
    record_pass "run_bytes_no_trailing_newline"
else
    record_fail "run_bytes_no_trailing_newline" "stdout=<<<$so>>> bytes=$(printf '%s' "$so" | wc -c)"
fi

# ===================== run: byte-level stdout preservation (with trailing newline) =====================
cat >"$SCRATCH/bytes_trail.json" <<'JSON'
{"jobs":[{"name":"a","command":"echo xyz"}]}
JSON
jobforge run --spec "$SCRATCH/bytes_trail.json" --results "$SCRATCH/bytes_trail.out.json" >/dev/null 2>&1
# Inspect the raw results file for the literal "xyz\n" string in stdout field.
if grep -q '"stdout": "xyz\\n"' "$SCRATCH/bytes_trail.out.json"; then
    record_pass "run_bytes_with_trailing_newline"
else
    record_fail "run_bytes_with_trailing_newline" "raw=$(grep stdout "$SCRATCH/bytes_trail.out.json" | head -1)"
fi

# ===================== run: non-ASCII UTF-8 verbatim in results =====================
cat >"$SCRATCH/utf8.json" <<'JSON'
{"jobs":[{"name":"a","command":"printf '\\xe4\\xbd\\xa0\\xe5\\xa5\\xbd'"}]}
JSON
jobforge run --spec "$SCRATCH/utf8.json" --results "$SCRATCH/utf8.out.json" >/dev/null 2>&1
# Verify raw UTF-8 bytes for "你好" appear in the results file, not escaped \u sequences.
if grep -q $'\xe4\xbd\xa0\xe5\xa5\xbd' "$SCRATCH/utf8.out.json" \
   && ! grep -q '\\u4f60' "$SCRATCH/utf8.out.json"; then
    record_pass "run_utf8_verbatim"
else
    record_fail "run_utf8_verbatim" "raw=$(grep stdout "$SCRATCH/utf8.out.json" | head -1 | od -c | head -3)"
fi

# ===================== run: HTML-like chars not escaped =====================
cat >"$SCRATCH/html.json" <<'JSON'
{"jobs":[{"name":"a","command":"printf '<a&b>'"}]}
JSON
jobforge run --spec "$SCRATCH/html.json" --results "$SCRATCH/html.out.json" >/dev/null 2>&1
if grep -q '"stdout": "<a&b>"' "$SCRATCH/html.out.json" \
   && ! grep -q '\\u003' "$SCRATCH/html.out.json" \
   && ! grep -q '\\u0026' "$SCRATCH/html.out.json"; then
    record_pass "run_html_chars_verbatim"
else
    record_fail "run_html_chars_verbatim" "raw=$(grep stdout "$SCRATCH/html.out.json" | head -1)"
fi

# ===================== run: signal termination maps to 128+N =====================
cat >"$SCRATCH/sig.json" <<'JSON'
{"jobs":[{"name":"a","command":"kill -TERM $$"}]}
JSON
jobforge run --spec "$SCRATCH/sig.json" --results "$SCRATCH/sig.out.json" >/dev/null 2>&1
code=$?
ec=$(jq -r '.jobs[0].exit_code' "$SCRATCH/sig.out.json" 2>/dev/null)
st=$(jq -r '.jobs[0].status' "$SCRATCH/sig.out.json" 2>/dev/null)
if [ "$code" = "1" ] && [ "$ec" = "143" ] && [ "$st" = "failed" ]; then
    record_pass "run_signal_exit_code"
else
    record_fail "run_signal_exit_code" "exit=$code ec=$ec st=$st"
fi

# ===================== run: invalid UTF-8 → U+FFFD replacement =====================
cat >"$SCRATCH/bad_utf8.json" <<'JSON'
{"jobs":[{"name":"b","command":"printf '\\xff\\xfe'"}]}
JSON
jobforge run --spec "$SCRATCH/bad_utf8.json" --results "$SCRATCH/bad_utf8.out.json" >/dev/null 2>&1
# U+FFFD is 0xEF 0xBF 0xBD. Expect two replacement characters in stdout string.
if python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
s=d["jobs"][0]["stdout"]
# Must contain U+FFFD (replacement); must NOT contain raw 0xFF / 0xFE bytes.
assert "\ufffd" in s, "no U+FFFD"
print("ok")
' "$SCRATCH/bad_utf8.out.json" >/dev/null 2>&1; then
    record_pass "run_invalid_utf8_replaced"
else
    record_fail "run_invalid_utf8_replaced" "no U+FFFD in stdout"
fi

# ===================== run: DEL and slash not escaped =====================
cat >"$SCRATCH/del.json" <<'JSON'
{"jobs":[{"name":"d","command":"printf 'a/b\\177c'"}]}
JSON
jobforge run --spec "$SCRATCH/del.json" --results "$SCRATCH/del.out.json" >/dev/null 2>&1
# raw bytes in the file must include literal '/' and 0x7F, not \/ or \u007f
if grep -q '\\u007f' "$SCRATCH/del.out.json" || grep -q '\\/' "$SCRATCH/del.out.json"; then
    record_fail "run_del_slash_unescaped" "found escaped form"
else
    # and the stdout decodes to a/b\x7Fc
    if python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
assert d["jobs"][0]["stdout"] == "a/b\x7fc"
' "$SCRATCH/del.out.json"; then
        record_pass "run_del_slash_unescaped"
    else
        record_fail "run_del_slash_unescaped" "stdout mismatch"
    fi
fi

# ===================== run: results file key order =====================
cat >"$SCRATCH/ko.json" <<'JSON'
{"jobs":[{"name":"a","command":"true"}]}
JSON
jobforge run --spec "$SCRATCH/ko.json" --results "$SCRATCH/ko.out.json" >/dev/null 2>&1
# Extract the order of keys in the first job object.
order=$(python3 -c 'import json,sys
with open(sys.argv[1]) as f:
    data=f.read()
# We need raw key order, so parse with object_pairs_hook
import json as j
d=j.loads(data, object_pairs_hook=lambda pairs: pairs)
# top-level is list of (key, value); jobs is the list
top_keys=[k for k,_ in d]
# find jobs entry
jobs_val=dict(d)["jobs"]
job0_keys=[k for k,_ in jobs_val[0]]
print(",".join(top_keys)+"|"+",".join(job0_keys))' "$SCRATCH/ko.out.json")
if [ "$order" = "on_failure,jobs|name,status,exit_code,stdout,stderr" ]; then
    record_pass "run_results_key_order"
else
    record_fail "run_results_key_order" "got=$order"
fi

# ===================== run: results file ends with single \n =====================
last=$(tail -c 1 "$SCRATCH/ko.out.json" | od -An -tx1 | tr -d ' ')
if [ "$last" = "0a" ]; then
    # also check only one trailing newline (i.e. penultimate is not \n)
    pen=$(tail -c 2 "$SCRATCH/ko.out.json" | head -c 1 | od -An -tx1 | tr -d ' ')
    if [ "$pen" != "0a" ]; then
        record_pass "run_results_trailing_newline"
    else
        record_fail "run_results_trailing_newline" "double newline"
    fi
else
    record_fail "run_results_trailing_newline" "last=0x$last"
fi

# ===================== err: global precedence (row number wins over file order) =====================
# jobs[0] has invalid_command (row 6) — but jobs[1] has invalid_name (row 4).
# Global row precedence says invalid_name wins even though the offending job
# comes later in file order.
cat >"$SCRATCH/prec.json" <<'JSON'
{"jobs":[
  {"name":"good","command":""},
  {"name":"1bad","command":"true"}
]}
JSON
out=$(jobforge plan --spec "$SCRATCH/prec.json" 2>&1 1>/dev/null)
code=$?
if [ "$code" = "2" ] && printf '%s' "$out" | grep -q '^error: invalid_name: invalid name: 1bad$'; then
    record_pass "err_precedence_row_wins_over_file_order"
else
    record_fail "err_precedence_row_wins_over_file_order" "exit=$code out=<<<$out>>>"
fi

# ===================== err: multi-SCC cycle globally smallest =====================
# Two disjoint cycles: {m,n} and {a,b}. Expect cycle starting at 'a'
# (globally lex-smallest participant), NOT 'm' (first-discovered-SCC).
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
    record_pass "err_cycle_multi_scc_globally_smallest"
else
    record_fail "err_cycle_multi_scc_globally_smallest" "exit=$code out=<<<$out>>>"
fi

# ===================== plan: case-sensitive byte-wise ordering =====================
# Mixed-case names at the same level must sort by strict byte comparison:
# uppercase < lowercase, so order is Apple, Zebra, apple.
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
    record_pass "plan_case_sensitive_order"
else
    record_fail "plan_case_sensitive_order" "exit=$code got=<<<$got>>>"
fi

# ===================== summary + reward =====================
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
