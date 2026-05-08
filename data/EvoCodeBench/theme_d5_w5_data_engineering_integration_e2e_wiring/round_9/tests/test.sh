#!/bin/bash
# Round 9 tests: window stage (tumble/slide/watermark), rank percent formula
# conflict, and retroactive summary-line change (adds dropped_late=0).

set -u

mkdir -p /logs/verifier
WORK="$(mktemp -d)"
cd "$WORK"

ALL_OK=1
FAIL() { echo "FAIL: $1"; ALL_OK=0; }

# 0. binary present (or build now)
if [ ! -x /app/flowctl ]; then
  (cd /app && go build -o /app/flowctl ./cmd/flowctl) || FAIL "binary build"
fi
[ -x /app/flowctl ] || FAIL "binary present"

run_ok() {
  local dir="$1"
  /app/flowctl run --config "$dir/pipe.yaml" >"$dir/stdout" 2>"$dir/stderr"
  return $?
}

run_strict() {
  local dir="$1"
  /app/flowctl run --config "$dir/pipe.yaml" --strict >"$dir/stdout" 2>"$dir/stderr"
  return $?
}

check_pass() {
  local case="$1"
  local got="$2"
  local want="$3"
  if [ "$got" = "$want" ]; then
    echo "PASS: $case"
  else
    FAIL "$case: got <<<$got>>> want <<<$want>>>"
  fi
}

check_grep() {
  local case="$1"
  local file="$2"
  local pat="$3"
  if grep -E -q "$pat" "$file"; then
    echo "PASS: $case"
  else
    FAIL "$case: expected /$pat/ in $(cat "$file")"
  fi
}

# ======================================================================
# Round 9 window stage -- tumble happy paths
# ======================================================================

# --- c1: instruction tumble example byte-for-byte ---
mkdir -p c1
cat > c1/events.csv <<'CSV'
ts,region,amount
10,us,5
25,us,7
40,eu,3
70,us,9
CSV
cat > c1/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 30
        origin: 0
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: total
      - op: count
        into: n
    window_start_into: win_start
    window_end_into: win_end
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c1; then
  EXPECTED='{"region":"us","win_start":"0","win_end":"30","total":"12","n":"2"}
{"region":"eu","win_start":"30","win_end":"60","total":"3","n":"1"}
{"region":"us","win_start":"60","win_end":"90","total":"9","n":"1"}'
  check_pass "c1 window tumble example out" "$(cat c1/out.jsonl)" "$EXPECTED"
  check_grep "c1 window tumble example stderr" c1/stderr '^flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0$'
else
  FAIL "c1 run: $(cat c1/stderr)"
fi

# --- c2: single tumble window with one record, sum ---
mkdir -p c2
cat > c2/in.csv <<'CSV'
ts,amount
10,42
CSV
cat > c2/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c2; then
  EXPECTED='{"ws":"0","we":"60","total":"42"}'
  check_pass "c2 single-record tumble" "$(cat c2/out.jsonl)" "$EXPECTED"
else
  FAIL "c2 run: $(cat c2/stderr)"
fi

# --- c3: tumble with float timestamps ---
mkdir -p c3
cat > c3/in.csv <<'CSV'
ts,amount
10.5,5
11.25,7
CSV
cat > c3/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 10
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c3; then
  EXPECTED='{"ws":"10","we":"20","total":"12"}'
  check_pass "c3 tumble float ts" "$(cat c3/out.jsonl)" "$EXPECTED"
else
  FAIL "c3 run: $(cat c3/stderr)"
fi

# --- c4: tumble origin shifts windows (origin=5, size=10) ---
mkdir -p c4
cat > c4/in.csv <<'CSV'
ts,amount
7,1
12,2
20,3
CSV
cat > c4/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 10
        origin: 5
    aggregates:
      - op: sum
        column: amount
        into: t
    window_start_into: s
    window_end_into: e
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c4; then
  EXPECTED='{"s":"5","e":"15","t":"3"}
{"s":"15","e":"25","t":"3"}'
  check_pass "c4 tumble origin shift" "$(cat c4/out.jsonl)" "$EXPECTED"
else
  FAIL "c4 run: $(cat c4/stderr)"
fi

# --- c5: tumble with no partition_by (single global) ---
mkdir -p c5
cat > c5/in.csv <<'CSV'
ts,amount
10,5
20,7
CSV
cat > c5/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 30
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c5; then
  EXPECTED='{"ws":"0","we":"30","total":"12"}'
  check_pass "c5 tumble no partition" "$(cat c5/out.jsonl)" "$EXPECTED"
else
  FAIL "c5 run: $(cat c5/stderr)"
fi

# --- c6: tumble multi-partition (region, tier) ---
mkdir -p c6
cat > c6/in.csv <<'CSV'
ts,region,tier,amount
10,us,A,5
15,us,B,3
20,us,A,2
CSV
cat > c6/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 30
    partition_by: [region, tier]
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c6; then
  EXPECTED='{"region":"us","tier":"A","ws":"0","we":"30","total":"7"}
{"region":"us","tier":"B","ws":"0","we":"30","total":"3"}'
  check_pass "c6 tumble multi-partition" "$(cat c6/out.jsonl)" "$EXPECTED"
else
  FAIL "c6 run: $(cat c6/stderr)"
fi

# ======================================================================
# Round 9 window stage -- slide happy paths
# ======================================================================

# --- c7: instruction slide example byte-for-byte ---
mkdir -p c7
cat > c7/events.csv <<'CSV'
ts,region,amount
10,us,5
25,us,7
40,eu,3
70,us,9
CSV
cat > c7/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      slide:
        size: 30
        step: 15
        origin: 0
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: win_start
    window_end_into: win_end
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c7; then
  EXPECTED='{"region":"us","win_start":"0","win_end":"30","total":"12"}
{"region":"eu","win_start":"15","win_end":"45","total":"3"}
{"region":"us","win_start":"15","win_end":"45","total":"7"}
{"region":"eu","win_start":"30","win_end":"60","total":"3"}
{"region":"us","win_start":"45","win_end":"75","total":"9"}
{"region":"us","win_start":"60","win_end":"90","total":"9"}'
  check_pass "c7 window slide example" "$(cat c7/out.jsonl)" "$EXPECTED"
  check_grep "c7 slide stderr" c7/stderr '^flowctl: processed=4 emitted=6 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0$'
else
  FAIL "c7 run: $(cat c7/stderr)"
fi

# --- c8: slide step==size matches tumble ---
mkdir -p c8t c8s
for sd in c8t c8s; do
cat > $sd/in.csv <<'CSV'
ts,amount
5,1
15,2
25,3
CSV
done
cat > c8t/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 10
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
cat > c8s/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      slide:
        size: 10
        step: 10
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c8t; run_ok c8s
if [ -f c8t/out.jsonl ] && [ -f c8s/out.jsonl ]; then
  check_pass "c8 slide-eq-size matches tumble" "$(cat c8s/out.jsonl)" "$(cat c8t/out.jsonl)"
else
  FAIL "c8 pipelines failed"
fi

# --- c9: slide size=30 step=10, t=15 -> 2 windows [0,30) [10,40) ---
mkdir -p c9
cat > c9/in.csv <<'CSV'
ts,amount
15,7
CSV
cat > c9/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      slide:
        size: 30
        step: 10
        origin: 0
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c9; then
  EXPECTED='{"ws":"0","we":"30","s":"7"}
{"ws":"10","we":"40","s":"7"}'
  check_pass "c9 slide windows for t=15" "$(cat c9/out.jsonl)" "$EXPECTED"
else
  FAIL "c9 run: $(cat c9/stderr)"
fi

# ======================================================================
# Round 9 window stage -- aggregate ops
# ======================================================================

# --- c10: count op ---
mkdir -p c10
cat > c10/in.csv <<'CSV'
ts,amount
1,5
2,7
3,
CSV
cat > c10/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: count
        into: n
    window_start_into: s
    window_end_into: e
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c10; then
  EXPECTED='{"s":"0","e":"60","n":"3"}'
  check_pass "c10 count op" "$(cat c10/out.jsonl)" "$EXPECTED"
else
  FAIL "c10 run: $(cat c10/stderr)"
fi

# --- c11: avg op ---
mkdir -p c11
cat > c11/in.csv <<'CSV'
ts,amount
1,10
2,20
3,30
CSV
cat > c11/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: avg
        column: amount
        into: a
    window_start_into: s
    window_end_into: e
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c11; then
  EXPECTED='{"s":"0","e":"60","a":"20"}'
  check_pass "c11 avg op" "$(cat c11/out.jsonl)" "$EXPECTED"
else
  FAIL "c11 run: $(cat c11/stderr)"
fi

# --- c12: avg of empty window (emit_empty_windows=true) -> "" ---
mkdir -p c12
cat > c12/in.csv <<'CSV'
ts,amount
1,10
121,20
CSV
cat > c12/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: avg
        column: amount
        into: a
      - op: count
        into: n
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
    emit_empty_windows: true
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c12; then
  EXPECTED='{"ws":"0","we":"60","a":"10","n":"1","sm":"10"}
{"ws":"60","we":"120","a":"","n":"0","sm":"0"}
{"ws":"120","we":"180","a":"20","n":"1","sm":"20"}'
  check_pass "c12 emit_empty_windows avg" "$(cat c12/out.jsonl)" "$EXPECTED"
else
  FAIL "c12 run: $(cat c12/stderr)"
fi

# --- c13: min/max ops ---
mkdir -p c13
cat > c13/in.csv <<'CSV'
ts,amount
1,5
2,20
3,1
4,10
CSV
cat > c13/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: min
        column: amount
        into: lo
      - op: max
        column: amount
        into: hi
    window_start_into: s
    window_end_into: e
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c13; then
  EXPECTED='{"s":"0","e":"60","lo":"1","hi":"20"}'
  check_pass "c13 min/max" "$(cat c13/out.jsonl)" "$EXPECTED"
else
  FAIL "c13 run: $(cat c13/stderr)"
fi

# --- c14: first/last in INGEST order (not event-time order) ---
mkdir -p c14
cat > c14/in.csv <<'CSV'
ts,val
20,B
10,A
30,C
CSV
cat > c14/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: first
        column: val
        into: f
      - op: last
        column: val
        into: l
    window_start_into: s
    window_end_into: e
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c14; then
  EXPECTED='{"s":"0","e":"60","f":"B","l":"C"}'
  check_pass "c14 first/last ingest order" "$(cat c14/out.jsonl)" "$EXPECTED"
else
  FAIL "c14 run: $(cat c14/stderr)"
fi

# --- c15: multiple aggregates in one stage ---
mkdir -p c15
cat > c15/in.csv <<'CSV'
ts,amount
1,10
2,20
3,30
CSV
cat > c15/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: sm
      - op: count
        into: n
      - op: avg
        column: amount
        into: a
    window_start_into: s
    window_end_into: e
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c15; then
  EXPECTED='{"s":"0","e":"60","sm":"60","n":"3","a":"20"}'
  check_pass "c15 multi-aggregate" "$(cat c15/out.jsonl)" "$EXPECTED"
else
  FAIL "c15 run: $(cat c15/stderr)"
fi

# ======================================================================
# Round 9 window stage -- time formats
# ======================================================================

# --- c16: unix_millis tumble ---
mkdir -p c16
cat > c16/in.csv <<'CSV'
ts,amount
10000,5
20000,7
CSV
cat > c16/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_millis
    window:
      tumble:
        size: 60000
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c16; then
  EXPECTED='{"ws":"0","we":"60000","s":"12"}'
  check_pass "c16 unix_millis tumble" "$(cat c16/out.jsonl)" "$EXPECTED"
else
  FAIL "c16 run: $(cat c16/stderr)"
fi

# --- c17: rfc3339 tumble ---
mkdir -p c17
cat > c17/in.csv <<'CSV'
ts,amount
2026-01-01T00:00:10Z,5
2026-01-01T00:00:25Z,7
CSV
cat > c17/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: rfc3339
    window:
      tumble:
        size: 30
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c17; then
  EXPECTED='{"ws":"2026-01-01T00:00:00Z","we":"2026-01-01T00:00:30Z","s":"12"}'
  check_pass "c17 rfc3339 tumble" "$(cat c17/out.jsonl)" "$EXPECTED"
else
  FAIL "c17 run: $(cat c17/stderr)"
fi

# --- c18: emit_time_format differs ---
mkdir -p c18
cat > c18/in.csv <<'CSV'
ts,amount
0,5
15,7
CSV
cat > c18/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 30
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    emit_time_format: rfc3339
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c18; then
  EXPECTED='{"ws":"1970-01-01T00:00:00Z","we":"1970-01-01T00:00:30Z","s":"12"}'
  check_pass "c18 emit_time_format rfc3339" "$(cat c18/out.jsonl)" "$EXPECTED"
else
  FAIL "c18 run: $(cat c18/stderr)"
fi

# ======================================================================
# Round 9 window stage -- lateness
# ======================================================================

# --- c19: on_late drop (default); dropped_late=1 ---
mkdir -p c19
cat > c19/in.csv <<'CSV'
ts,amount
10,5
100,7
20,9
CSV
cat > c19/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c19; then
  check_grep "c19 dropped_late=1" c19/stderr 'dropped_late=1'
  check_grep "c19 drop late row" c19/stderr 'flowctl: window: drop late row 3'
else
  FAIL "c19 run: $(cat c19/stderr)"
fi

# --- c20: on_late include ---
mkdir -p c20
cat > c20/in.csv <<'CSV'
ts,amount
10,5
100,7
20,9
CSV
cat > c20/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    on_late: include
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c20; then
  EXPECTED='{"ws":"0","we":"60","s":"14"}
{"ws":"60","we":"120","s":"7"}'
  check_pass "c20 on_late include" "$(cat c20/out.jsonl)" "$EXPECTED"
else
  FAIL "c20 run: $(cat c20/stderr)"
fi

# --- c21: on_late error aborts ---
mkdir -p c21
cat > c21/in.csv <<'CSV'
ts,amount
10,5
100,7
20,9
CSV
cat > c21/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    on_late: error
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c21; then
  FAIL "c21 should have failed"
fi
check_grep "c21 late error" c21/stderr 'flowctl: window: late row 3 beyond allowed_lateness'

# --- c22: allowed_lateness keeps within-lateness records ---
mkdir -p c22
cat > c22/in.csv <<'CSV'
ts,amount
10,5
100,7
80,9
CSV
cat > c22/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    allowed_lateness: 30
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c22; then
  check_grep "c22 allowed_lateness no drops" c22/stderr 'dropped_late=0'
  EXPECTED='{"ws":"0","we":"60","s":"5"}
{"ws":"60","we":"120","s":"16"}'
  check_pass "c22 allowed_lateness output" "$(cat c22/out.jsonl)" "$EXPECTED"
else
  FAIL "c22 run: $(cat c22/stderr)"
fi

# --- c23: --strict + on_late drop aborts ---
mkdir -p c23
cat > c23/in.csv <<'CSV'
ts,amount
10,5
100,7
20,9
CSV
cat > c23/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_strict c23; then
  FAIL "c23 should have failed"
fi
check_grep "c23 strict late" c23/stderr 'strict: late row 3'

# ======================================================================
# Round 9 window stage -- missing / non-parseable time
# ======================================================================

# --- c24: on_missing_time error (default) aborts ---
mkdir -p c24
cat > c24/in.csv <<'CSV'
ts,amount
10,5
,7
CSV
cat > c24/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c24; then
  FAIL "c24 should have failed"
fi
check_grep "c24 missing time error" c24/stderr 'flowctl: window: missing column ts at row 2'

# --- c25: on_missing_time drop increments dropped_missing ---
mkdir -p c25
cat > c25/in.csv <<'CSV'
ts,amount
10,5
,7
CSV
cat > c25/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    on_missing_time: drop
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c25; then
  check_grep "c25 dropped_missing=1" c25/stderr 'dropped_missing=1'
  check_grep "c25 drop missing-time stderr" c25/stderr 'flowctl: window: drop missing-time row 2'
else
  FAIL "c25 run: $(cat c25/stderr)"
fi

# --- c26: on_non_parseable_time error aborts ---
mkdir -p c26
cat > c26/in.csv <<'CSV'
ts,amount
10,5
abc,7
CSV
cat > c26/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c26; then
  FAIL "c26 should have failed"
fi
check_grep "c26 non-parseable error" c26/stderr 'flowctl: window: non-parseable time value in column ts at row 2'

# --- c27: on_non_parseable_time drop ---
mkdir -p c27
cat > c27/in.csv <<'CSV'
ts,amount
10,5
abc,7
CSV
cat > c27/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    on_non_parseable_time: drop
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c27; then
  check_grep "c27 dropped_nonnumeric=1" c27/stderr 'dropped_nonnumeric=1'
  check_grep "c27 drop non-parseable stderr" c27/stderr 'flowctl: window: drop non-parseable-time row 2'
else
  FAIL "c27 run: $(cat c27/stderr)"
fi

# --- c28: empty-string event-time treated as missing ---
mkdir -p c28
cat > c28/in.csv <<'CSV'
ts,amount
10,5
,7
CSV
cat > c28/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    on_missing_time: drop
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c28; then
  check_grep "c28 empty as missing" c28/stderr 'dropped_missing=1'
else
  FAIL "c28 run: $(cat c28/stderr)"
fi

# ======================================================================
# Round 9 window stage -- emit_empty_windows
# ======================================================================

# --- c29: emit_empty_windows=true synthesizes between ---
mkdir -p c29
cat > c29/in.csv <<'CSV'
ts,amount
1,5
121,7
CSV
cat > c29/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_empty_windows: true
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c29; then
  EXPECTED='{"ws":"0","we":"60","s":"5","n":"1"}
{"ws":"60","we":"120","s":"0","n":"0"}
{"ws":"120","we":"180","s":"7","n":"1"}'
  check_pass "c29 emit_empty_windows synthesized" "$(cat c29/out.jsonl)" "$EXPECTED"
else
  FAIL "c29 run: $(cat c29/stderr)"
fi

# --- c30: no leading/trailing empty synthesis ---
mkdir -p c30
cat > c30/in.csv <<'CSV'
ts,amount
61,5
62,7
CSV
cat > c30/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: s
    window_start_into: ws
    window_end_into: we
    emit_empty_windows: true
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c30; then
  EXPECTED='{"ws":"60","we":"120","s":"12"}'
  check_pass "c30 no leading/trailing empty" "$(cat c30/out.jsonl)" "$EXPECTED"
else
  FAIL "c30 run: $(cat c30/stderr)"
fi

# ======================================================================
# Round 9 window stage -- aggregate cells
# ======================================================================

# --- c31: missing amount row counted, cell skipped ---
mkdir -p c31
cat > c31/in.csv <<'CSV'
ts,amount
1,10
2,
3,20
CSV
cat > c31/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: sm
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c31; then
  EXPECTED='{"ws":"0","we":"60","sm":"30","n":"3"}'
  check_pass "c31 skip-cell keep-row" "$(cat c31/out.jsonl)" "$EXPECTED"
else
  FAIL "c31 run: $(cat c31/stderr)"
fi

# --- c32: non-parseable aggregate value aborts ---
mkdir -p c32
cat > c32/in.csv <<'CSV'
ts,amount
1,10
2,abc
CSV
cat > c32/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c32; then
  FAIL "c32 should have failed"
fi
check_grep "c32 non-numeric aggregate value" c32/stderr 'flowctl: window: non-numeric value in aggregate column amount at row 2'

# ======================================================================
# Round 9 window stage -- config errors
# ======================================================================

# --- c33: missing time_column ---
mkdir -p c33
cat > c33/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c33/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c33; then
  FAIL "c33 should have failed"
fi
check_grep "c33 missing time_column" c33/stderr 'config: window: time_column must be a non-empty string'

# --- c34: bad time_format ---
mkdir -p c34
cat > c34/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c34/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: bogus
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c34; then
  FAIL "c34 should have failed"
fi
check_grep "c34 bad time_format" c34/stderr 'config: window: time_format must be unix_seconds, unix_millis, or rfc3339'

# --- c35: both tumble and slide ---
mkdir -p c35
cat > c35/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c35/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
      slide:
        size: 60
        step: 30
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c35; then
  FAIL "c35 should have failed"
fi
check_grep "c35 both tumble and slide" c35/stderr 'config: window: exactly one of window.tumble, window.slide, or window.session is required'

# --- c36: slide.step > slide.size ---
mkdir -p c36
cat > c36/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c36/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      slide:
        size: 10
        step: 20
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c36; then
  FAIL "c36 should have failed"
fi
check_grep "c36 step > size" c36/stderr 'config: window: slide.step must be <= slide.size'

# --- c37: empty aggregates list ---
mkdir -p c37
cat > c37/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c37/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates: []
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c37; then
  FAIL "c37 should have failed"
fi
check_grep "c37 empty aggregates" c37/stderr 'config: window: aggregates must be a non-empty list'

# --- c38: count op with column set ---
mkdir -p c38
cat > c38/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c38/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: count
        column: amount
        into: n
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c38; then
  FAIL "c38 should have failed"
fi
check_grep "c38 count with column" c38/stderr 'config: window: aggregates\[0\] count does not accept column'

# --- c39: sum op without column ---
mkdir -p c39
cat > c39/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c39/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c39; then
  FAIL "c39 should have failed"
fi
check_grep "c39 sum without column" c39/stderr 'config: window: aggregates\[0\] op sum requires column'

# --- c40: duplicate into in aggregates ---
mkdir -p c40
cat > c40/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c40/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: x
      - op: count
        into: x
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c40; then
  FAIL "c40 should have failed"
fi
check_grep "c40 dup into" c40/stderr 'config: window: aggregates has duplicate into x'

# --- c41: window_start_into collides with aggregate into ---
mkdir -p c41
cat > c41/in.csv <<'CSV'
ts,amount
1,5
CSV
cat > c41/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: ws
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c41; then
  FAIL "c41 should have failed"
fi
check_grep "c41 wsinto collides" c41/stderr 'config: window: aggregates\[0\].into ws collides with window_start_into'

# ======================================================================
# Round 9 window stage -- ordering
# ======================================================================

# --- c42: ordering by (win_start, win_end, partition) ---
mkdir -p c42
cat > c42/in.csv <<'CSV'
ts,region,amount
10,zz,1
20,aa,2
70,zz,3
80,aa,4
CSV
cat > c42/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c42; then
  EXPECTED='{"region":"aa","ws":"0","we":"60","sm":"2"}
{"region":"zz","ws":"0","we":"60","sm":"1"}
{"region":"aa","ws":"60","we":"120","sm":"4"}
{"region":"zz","ws":"60","we":"120","sm":"3"}'
  check_pass "c42 order (start,end,partition)" "$(cat c42/out.jsonl)" "$EXPECTED"
else
  FAIL "c42 run: $(cat c42/stderr)"
fi

# ======================================================================
# Round 9 window stage -- interactions (chains)
# ======================================================================

# --- c43: window -> sort (string null-last on partition) ---
mkdir -p c43
cat > c43/in.csv <<'CSV'
ts,region,amount
10,us,5
20,eu,3
30,,7
CSV
cat > c43/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
  - type: sort
    keys:
      - column: region
        as: string
        order: asc
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c43; then
  EXPECTED='{"region":"eu","ws":"0","we":"60","sm":"3"}
{"region":"us","ws":"0","we":"60","sm":"5"}
{"region":"","ws":"0","we":"60","sm":"7"}'
  check_pass "c43 window then sort string null-last" "$(cat c43/out.jsonl)" "$EXPECTED"
else
  FAIL "c43 run: $(cat c43/stderr)"
fi

# --- c44: window -> bucket ---
mkdir -p c44
cat > c44/in.csv <<'CSV'
ts,amount
1,5
2,50
61,150
CSV
cat > c44/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
  - type: bucket
    column: sm
    into: tier
    edges: [0, 50, 100, 200]
    labels: [low, mid, hi]
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c44; then
  EXPECTED='{"ws":"0","we":"60","sm":"55","tier":"mid"}
{"ws":"60","we":"120","sm":"150","tier":"hi"}'
  check_pass "c44 window then bucket" "$(cat c44/out.jsonl)" "$EXPECTED"
else
  FAIL "c44 run: $(cat c44/stderr)"
fi

# --- c45: window -> rank percent (new denominator) ---
mkdir -p c45
cat > c45/in.csv <<'CSV'
ts,region,amount
10,a,1
10,b,2
10,c,3
10,d,4
CSV
cat > c45/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble:
        size: 60
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: sm
    window_start_into: ws
    window_end_into: we
  - type: rank
    order_by:
      - column: sm
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c45; then
  EXPECTED='{"region":"a","ws":"0","we":"60","sm":"1","pct":"0.000000"}
{"region":"b","ws":"0","we":"60","sm":"2","pct":"0.250000"}
{"region":"c","ws":"0","we":"60","sm":"3","pct":"0.500000"}
{"region":"d","ws":"0","we":"60","sm":"4","pct":"0.750000"}'
  check_pass "c45 window then rank percent" "$(cat c45/out.jsonl)" "$EXPECTED"
else
  FAIL "c45 run: $(cat c45/stderr)"
fi

# ======================================================================
# Round 9 rank percent conflict
# ======================================================================

# --- c46: instruction rank percent example byte-for-byte ---
mkdir -p c46
cat > c46/in.csv <<'CSV'
id,amount
a,10
b,20
c,30
d,40
CSV
cat > c46/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: amount
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c46; then
  EXPECTED='{"id":"a","amount":"10","pct":"0.000000"}
{"id":"b","amount":"20","pct":"0.250000"}
{"id":"c","amount":"30","pct":"0.500000"}
{"id":"d","amount":"40","pct":"0.750000"}'
  check_pass "c46 rank percent example" "$(cat c46/out.jsonl)" "$EXPECTED"
  check_grep "c46 summary dropped_late" c46/stderr 'dropped_late=0'
else
  FAIL "c46 run: $(cat c46/stderr)"
fi

# --- c47: single-record partition -> 0.000000 ---
mkdir -p c47
cat > c47/in.csv <<'CSV'
id,amount
a,10
CSV
cat > c47/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: amount
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c47; then
  EXPECTED='{"id":"a","amount":"10","pct":"0.000000"}'
  check_pass "c47 single-record rank percent" "$(cat c47/out.jsonl)" "$EXPECTED"
else
  FAIL "c47 run: $(cat c47/stderr)"
fi

# --- c48: two-record partition -> 0.000000 and 0.500000 ---
mkdir -p c48
cat > c48/in.csv <<'CSV'
id,amount
a,10
b,20
CSV
cat > c48/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: amount
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c48; then
  EXPECTED='{"id":"a","amount":"10","pct":"0.000000"}
{"id":"b","amount":"20","pct":"0.500000"}'
  check_pass "c48 two-record rank percent" "$(cat c48/out.jsonl)" "$EXPECTED"
else
  FAIL "c48 run: $(cat c48/stderr)"
fi

# --- c49: tied records share pct; denominator = n_part ---
mkdir -p c49
cat > c49/in.csv <<'CSV'
id,amount
a,10
b,10
c,20
d,30
CSV
cat > c49/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: amount
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c49; then
  EXPECTED='{"id":"a","amount":"10","pct":"0.000000"}
{"id":"b","amount":"10","pct":"0.000000"}
{"id":"c","amount":"20","pct":"0.500000"}
{"id":"d","amount":"30","pct":"0.750000"}'
  check_pass "c49 ties share percent" "$(cat c49/out.jsonl)" "$EXPECTED"
else
  FAIL "c49 run: $(cat c49/stderr)"
fi

# --- c50: rank method=dense unchanged ---
mkdir -p c50
cat > c50/in.csv <<'CSV'
id,amount
a,10
b,10
c,20
d,30
CSV
cat > c50/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: amount
        as: number
        order: asc
        null_position: last
    method: dense
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c50; then
  EXPECTED='{"id":"a","amount":"10","r":"1"}
{"id":"b","amount":"10","r":"1"}
{"id":"c","amount":"20","r":"2"}
{"id":"d","amount":"30","r":"3"}'
  check_pass "c50 rank dense unchanged" "$(cat c50/out.jsonl)" "$EXPECTED"
else
  FAIL "c50 run: $(cat c50/stderr)"
fi

# ======================================================================
# Round 9 retroactive summary-line change
# ======================================================================

# --- c51: round-1-style filter pipeline summary has dropped_late=0 ---
mkdir -p c51
cat > c51/in.csv <<'CSV'
id,amount
1,5
2,10
3,20
CSV
cat > c51/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: amount
      op: ">="
      value: 10
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c51; then
  check_grep "c51 round-1 summary has dropped_late" c51/stderr '^flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0$'
else
  FAIL "c51 run: $(cat c51/stderr)"
fi

# --- c52: round-2-style group pipeline has 5-field summary ---
mkdir -p c52
cat > c52/in.csv <<'CSV'
region,amount
NA,10
NA,20
EU,5
CSV
cat > c52/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [region]
    aggregates:
      - as: total
        op: sum
        column: amount
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c52; then
  check_grep "c52 group summary 5-field" c52/stderr '^flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0$'
else
  FAIL "c52 run: $(cat c52/stderr)"
fi

# ======================================================================
# Round 9 hardening: session mode
# ======================================================================

# --- c53: session happy path (simple gap) ---
mkdir -p c53
cat > c53/events.csv <<'CSV'
ts,user,amount
10,a,1
12,a,2
15,a,3
100,a,4
103,a,5
CSV
cat > c53/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 30
    partition_by: [user]
    aggregates:
      - op: sum
        column: amount
        into: total
      - op: count
        into: n
    window_start_into: win_start
    window_end_into: win_end
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c53; then
  check_pass "c53 session two sessions" "$(cat c53/out.jsonl)" '{"user":"a","win_start":"10","win_end":"15","total":"6","n":"3"}
{"user":"a","win_start":"100","win_end":"103","total":"9","n":"2"}'
else
  FAIL "c53 run: $(cat c53/stderr)"
fi

# --- c54: session gap close — end is last_event_time, NOT last+gap ---
mkdir -p c54
cat > c54/events.csv <<'CSV'
ts,amount
5,1
10,2
45,3
CSV
cat > c54/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 30
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c54; then
  check_pass "c54 session end is last_event_time" "$(cat c54/out.jsonl)" '{"ws":"5","we":"10","total":"3"}
{"ws":"45","we":"45","total":"3"}'
else
  FAIL "c54 run: $(cat c54/stderr)"
fi

# --- c55: max_duration force-close ---
mkdir -p c55
cat > c55/events.csv <<'CSV'
ts,amount
0,1
50,2
100,3
105,4
CSV
cat > c55/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 60
        max_duration: 100
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c55; then
  # t=100 triggers max_duration close at ws+100=100, new session opens at 100
  # t=105 extends it — final session [100, 105]
  check_pass "c55 session max_duration force-close" "$(cat c55/out.jsonl)" '{"ws":"0","we":"100","n":"2"}
{"ws":"100","we":"105","n":"2"}'
else
  FAIL "c55 run: $(cat c55/stderr)"
fi

# --- c56: single-record session ---
mkdir -p c56
cat > c56/events.csv <<'CSV'
ts,amount
42,99
CSV
cat > c56/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 10
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c56; then
  check_pass "c56 single-record session start==end" "$(cat c56/out.jsonl)" '{"ws":"42","we":"42","total":"99"}'
else
  FAIL "c56 run: $(cat c56/stderr)"
fi

# --- c57: session late with on_late:include spawns mini-session ---
mkdir -p c57
cat > c57/events.csv <<'CSV'
ts,amount
100,1
110,2
50,9
CSV
cat > c57/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 20
    aggregates:
      - op: sum
        column: amount
        into: total
      - op: count
        into: n
    allowed_lateness: 10
    on_late: include
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c57; then
  # t=50 is late vs watermark 110 - lateness 10 = 100 -> t<100 so late
  # include → its own mini-session at [50,50] with value=9 count=1
  # original session [100,110] with value=3 count=2
  check_pass "c57 late include mini-session" "$(cat c57/out.jsonl)" '{"ws":"50","we":"50","total":"9","n":"1"}
{"ws":"100","we":"110","total":"3","n":"2"}'
else
  FAIL "c57 run: $(cat c57/stderr)"
fi

# --- c58: session on_late: drop ---
mkdir -p c58
cat > c58/events.csv <<'CSV'
ts,amount
100,1
110,2
50,9
CSV
cat > c58/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 20
    aggregates:
      - op: count
        into: n
    on_late: drop
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c58; then
  check_pass "c58 session drop late" "$(cat c58/out.jsonl)" '{"ws":"100","we":"110","n":"2"}'
  check_grep "c58 session stderr drop_late" c58/stderr '^flowctl: processed=3 emitted=1 dropped_nonnumeric=0 dropped_missing=0 dropped_late=1$'
else
  FAIL "c58 run: $(cat c58/stderr)"
fi

# --- c59: session config errors ---
mkdir -p c59a c59c c59d
# 59a: gap not positive
cat > c59a/in.csv <<'CSV'
ts
1
CSV
cat > c59a/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 0
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c59a; then FAIL "c59a should have failed"; fi
check_grep "c59a session.gap must be positive" c59a/stderr 'config: window: session.gap must be a positive finite number'

# 59b: max_duration not positive
cp -r c59a c59b
sed -i 's/gap: 0/gap: 30\n        max_duration: -5/' c59b/pipe.yaml
if run_ok c59b; then FAIL "c59b should have failed"; fi
check_grep "c59b session.max_duration must be positive" c59b/stderr 'config: window: session.max_duration must be a positive finite number'

# 59c: max_duration < gap
cat > c59c/in.csv <<'CSV'
ts
1
CSV
cat > c59c/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 30
        max_duration: 10
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c59c; then FAIL "c59c should have failed"; fi
check_grep "c59c max_duration >= gap" c59c/stderr 'config: window: session.max_duration must be >= session.gap'

# 59d: session + tumble: 3-way mutex error
cat > c59d/in.csv <<'CSV'
ts
1
CSV
cat > c59d/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 60}
      session: {gap: 30}
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c59d; then FAIL "c59d should have failed"; fi
check_grep "c59d 3-way mutex" c59d/stderr 'config: window: exactly one of window.tumble, window.slide, or window.session is required'

# --- c60: session ordering by (start asc, end asc, partition byte-lex) ---
mkdir -p c60
cat > c60/events.csv <<'CSV'
ts,user,amount
100,b,1
10,a,5
12,a,6
CSV
cat > c60/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 20
    partition_by: [user]
    aggregates:
      - op: sum
        column: amount
        into: total
    allowed_lateness: 1000
    on_late: include
    window_start_into: ws
    window_end_into: we
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c60; then
  check_pass "c60 session sort order" "$(cat c60/out.jsonl)" '{"user":"a","ws":"10","we":"12","total":"11"}
{"user":"b","ws":"100","we":"100","total":"1"}'
else
  FAIL "c60 run: $(cat c60/stderr)"
fi

# ======================================================================
# Round 9 hardening: p50 / p95 aggregates
# ======================================================================

# --- c61: p50 interpolation basic (even n) ---
mkdir -p c61
cat > c61/events.csv <<'CSV'
ts,v
1,1
2,2
3,3
4,4
CSV
cat > c61/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: p50
        column: v
        into: med
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c61; then
  # n=4, idx=(4-1)*0.5=1.5, lo=1 hi=2 frac=0.5, v[1]=2 v[2]=3 → 2.5
  check_pass "c61 p50 even n" "$(cat c61/out.jsonl)" '{"ws":"0","we":"100","med":"2.5"}'
else
  FAIL "c61 run: $(cat c61/stderr)"
fi

# --- c62: p95 interpolation ---
mkdir -p c62
cat > c62/events.csv <<'CSV'
ts,v
1,0
2,10
3,20
4,30
5,40
6,50
7,60
8,70
9,80
10,90
CSV
cat > c62/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: p95
        column: v
        into: p
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c62; then
  # n=10, idx=9*0.95=8.55, lo=8 hi=9 frac=0.55
  # sorted v[8]=80 v[9]=90 → 80 + 0.55*10 = 85.5 (approx; shortest-roundtrip repr)
  got=$(cat c62/out.jsonl)
  case "$got" in
    *'"p":"85.49999999999999"'*|*'"p":"85.5"'*) echo "PASS: c62 p95 interpolation" ;;
    *) FAIL "c62 p95 got $got";;
  esac
else
  FAIL "c62 run: $(cat c62/stderr)"
fi

# --- c63: p50 single value ---
mkdir -p c63
cat > c63/events.csv <<'CSV'
ts,v
1,42
CSV
cat > c63/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: p50
        column: v
        into: m
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c63; then
  check_pass "c63 p50 single value" "$(cat c63/out.jsonl)" '{"ws":"0","we":"100","m":"42"}'
else
  FAIL "c63 run: $(cat c63/stderr)"
fi

# --- c64: p50 empty cells (all missing) → "" ---
mkdir -p c64
cat > c64/events.csv <<'CSV'
ts,v
1,
2,
CSV
cat > c64/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: p50
        column: v
        into: m
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c64; then
  check_pass "c64 p50 empty cells" "$(cat c64/out.jsonl)" '{"ws":"0","we":"100","m":""}'
else
  FAIL "c64 run: $(cat c64/stderr)"
fi

# --- c65: p50 ties ---
mkdir -p c65
cat > c65/events.csv <<'CSV'
ts,v
1,5
2,5
3,5
CSV
cat > c65/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: p50
        column: v
        into: m
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c65; then
  # n=3, idx=2*0.5=1, lo=hi=1, → v[1]=5
  check_pass "c65 p50 ties" "$(cat c65/out.jsonl)" '{"ws":"0","we":"100","m":"5"}'
else
  FAIL "c65 run: $(cat c65/stderr)"
fi

# --- c66: p95 non-parseable abort ---
mkdir -p c66
cat > c66/events.csv <<'CSV'
ts,v
1,1
2,oops
3,3
CSV
cat > c66/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: p95
        column: v
        into: p
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c66; then FAIL "c66 should have failed"; fi
check_grep "c66 p95 non-parseable abort" c66/stderr 'flowctl: window: non-numeric value in aggregate column v at row 2'

# ======================================================================
# Round 9 hardening: stddev aggregate (sample stddev ddof=1)
# ======================================================================

# --- c67: stddev n=2 ---
mkdir -p c67
cat > c67/events.csv <<'CSV'
ts,v
1,1
2,3
CSV
cat > c67/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c67; then
  # mean=2 var = ((1-2)^2 + (3-2)^2)/1 = 2, stddev = sqrt(2) ~ 1.41421356...
  got=$(cat c67/out.jsonl)
  case "$got" in
    *'"sd":"1.414'*|*'"sd":"1.4142'*) echo "PASS: c67 stddev sqrt(2)" ;;
    *) FAIL "c67 stddev got $got";;
  esac
else
  FAIL "c67 run: $(cat c67/stderr)"
fi

# --- c68: stddev n=1 → "" ---
mkdir -p c68
cat > c68/events.csv <<'CSV'
ts,v
1,5
CSV
cat > c68/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c68; then
  check_pass "c68 stddev n=1" "$(cat c68/out.jsonl)" '{"ws":"0","we":"100","sd":""}'
else
  FAIL "c68 run: $(cat c68/stderr)"
fi

# --- c69: stddev n=5 ---
mkdir -p c69
cat > c69/events.csv <<'CSV'
ts,v
1,2
2,4
3,4
4,4
5,6
CSV
cat > c69/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c69; then
  # mean=4, sumsq=(2-4)^2+(4-4)^2+(4-4)^2+(4-4)^2+(6-4)^2 = 8, var=8/4=2, sd=sqrt(2)
  got=$(cat c69/out.jsonl)
  case "$got" in
    *'"sd":"1.414'*) echo "PASS: c69 stddev sqrt(2)" ;;
    *) FAIL "c69 stddev got $got";;
  esac
else
  FAIL "c69 run: $(cat c69/stderr)"
fi

# ======================================================================
# Round 9 hardening: distinct aggregate
# ======================================================================

# --- c70: distinct integer strings ---
mkdir -p c70
cat > c70/events.csv <<'CSV'
ts,u
1,alice
2,bob
3,alice
4,carol
CSV
cat > c70/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: distinct
        column: u
        into: d
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c70; then
  check_pass "c70 distinct 3" "$(cat c70/out.jsonl)" '{"ws":"0","we":"100","d":"3"}'
else
  FAIL "c70 run: $(cat c70/stderr)"
fi

# --- c71: distinct "1" vs "1.0" are different strings ---
mkdir -p c71
cat > c71/events.csv <<'CSV'
ts,v
1,1
2,1.0
3,1
CSV
cat > c71/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: distinct
        column: v
        into: d
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c71; then
  check_pass "c71 distinct raw strings" "$(cat c71/out.jsonl)" '{"ws":"0","we":"100","d":"2"}'
else
  FAIL "c71 run: $(cat c71/stderr)"
fi

# --- c72: distinct skips empty/missing cells ---
mkdir -p c72
cat > c72/events.csv <<'CSV'
ts,v
1,a
2,
3,b
4,
CSV
cat > c72/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: distinct
        column: v
        into: d
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c72; then
  check_pass "c72 distinct skip empty" "$(cat c72/out.jsonl)" '{"ws":"0","we":"100","d":"2"}'
else
  FAIL "c72 run: $(cat c72/stderr)"
fi

# --- c73: distinct all dup → 1 ---
mkdir -p c73
cat > c73/events.csv <<'CSV'
ts,v
1,x
2,x
3,x
CSV
cat > c73/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: distinct
        column: v
        into: d
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c73; then
  check_pass "c73 distinct all dup" "$(cat c73/out.jsonl)" '{"ws":"0","we":"100","d":"1"}'
else
  FAIL "c73 run: $(cat c73/stderr)"
fi

# ======================================================================
# Round 9 hardening: emit_schema = long
# ======================================================================

# --- c74: emit_schema long basic (one window, 2 aggregates) ---
mkdir -p c74
cat > c74/events.csv <<'CSV'
ts,region,amount
10,us,5
25,us,7
40,eu,3
CSV
cat > c74/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 30, origin: 0}
    partition_by: [region]
    aggregates:
      - op: sum
        column: amount
        into: total
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: metric
    metric_value_into: value
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c74; then
  # ordering: (ws,we,region,declared-agg-order)
  check_pass "c74 emit_schema long" "$(cat c74/out.jsonl)" '{"region":"us","ws":"0","we":"30","metric":"total","value":"12"}
{"region":"us","ws":"0","we":"30","metric":"n","value":"2"}
{"region":"eu","ws":"30","we":"60","metric":"total","value":"3"}
{"region":"eu","ws":"30","we":"60","metric":"n","value":"1"}'
  check_grep "c74 long summary emitted=4" c74/stderr '^flowctl: processed=3 emitted=4 dropped_nonnumeric=0 dropped_missing=0 dropped_late=0$'
else
  FAIL "c74 run: $(cat c74/stderr)"
fi

# --- c75: wide with metric_name_into is error ---
mkdir -p c75
cat > c75/in.csv <<'CSV'
ts,v
1,1
CSV
cat > c75/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: sum
        column: v
        into: s
    window_start_into: ws
    window_end_into: we
    metric_name_into: m
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c75; then FAIL "c75 should have failed"; fi
check_grep "c75 wide with metric_name_into" c75/stderr 'config: window: metric_name_into/metric_value_into are only valid when emit_schema is long'

# --- c76: long without metric_name_into is error ---
mkdir -p c76
cat > c76/in.csv <<'CSV'
ts,v
1,1
CSV
cat > c76/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: sum
        column: v
        into: s
    window_start_into: ws
    window_end_into: we
    emit_schema: long
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c76; then FAIL "c76 should have failed"; fi
check_grep "c76 long missing metric_name_into" c76/stderr 'config: window: emit_schema long requires metric_name_into and metric_value_into'

# --- c77: long metric_name_into collides with partition_by ---
mkdir -p c77
cat > c77/in.csv <<'CSV'
ts,r,v
1,x,1
CSV
cat > c77/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    partition_by: [r]
    aggregates:
      - op: sum
        column: v
        into: s
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: r
    metric_value_into: value
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c77; then FAIL "c77 should have failed"; fi
check_grep "c77 metric_name collides partition" c77/stderr 'metric_name_into collides with partition_by column r'

# --- c78: long ordering — 3 aggs, 2 windows ---
mkdir -p c78
cat > c78/events.csv <<'CSV'
ts,v
10,1
50,9
70,4
CSV
cat > c78/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 30}
    aggregates:
      - op: sum
        column: v
        into: s
      - op: count
        into: n
      - op: max
        column: v
        into: mx
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: metric
    metric_value_into: value
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c78; then
  check_pass "c78 long multi-window multi-agg" "$(cat c78/out.jsonl)" '{"ws":"0","we":"30","metric":"s","value":"1"}
{"ws":"0","we":"30","metric":"n","value":"1"}
{"ws":"0","we":"30","metric":"mx","value":"1"}
{"ws":"30","we":"60","metric":"s","value":"9"}
{"ws":"30","we":"60","metric":"n","value":"1"}
{"ws":"30","we":"60","metric":"mx","value":"9"}
{"ws":"60","we":"90","metric":"s","value":"4"}
{"ws":"60","we":"90","metric":"n","value":"1"}
{"ws":"60","we":"90","metric":"mx","value":"4"}'
else
  FAIL "c78 run: $(cat c78/stderr)"
fi

# ======================================================================
# Round 9 hardening: session + downstream / interactions
# ======================================================================

# --- c79: session → rank percent uses new (r-1)/n denominator ---
mkdir -p c79
cat > c79/events.csv <<'CSV'
ts,user,amount
10,a,1
11,a,2
12,a,3
100,a,4
101,a,5
CSV
cat > c79/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session: {gap: 30}
    partition_by: [user]
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
  - type: rank
    order_by:
      - column: total
        as: number
        order: asc
        null_position: last
    method: percent
    into: pct
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c79; then
  # two sessions: total=6, total=9. rank asc: r_1=1 (total=6), r_2=2 (total=9). n=2.
  # pct = (r-1)/n: 0/2=0.000000, 1/2=0.500000
  check_pass "c79 session → rank percent new denom" "$(cat c79/out.jsonl)" '{"user":"a","ws":"10","we":"12","total":"6","pct":"0.000000"}
{"user":"a","ws":"100","we":"101","total":"9","pct":"0.500000"}'
else
  FAIL "c79 run: $(cat c79/stderr)"
fi

# --- c80: session → bucket on numeric total ---
mkdir -p c80
cat > c80/events.csv <<'CSV'
ts,amount
1,10
2,20
40,5
CSV
cat > c80/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session: {gap: 20}
    aggregates:
      - op: sum
        column: amount
        into: total
    window_start_into: ws
    window_end_into: we
  - type: bucket
    column: total
    into: band
    edges: [10, 20]
    inclusive: right
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c80; then
  # session 1 ts 1,2: total=30 → (10,20] miss, >20 → over_label default = "_over_"
  # session 2 ts 40: total=5 → <=10 inclusive right? edges=[10,20]. value=5 -> [_under_,10] → 5 is in under? inclusive:right means left-open intervals (a,b]
  # edges=[10,20] with inclusive=right gives buckets: (-inf,10], (10,20], (20,+inf)
  # default labels (rounds 5-8): in round_8 inclusive=right uses "(-inf,10]" style? simplest — just check the column is populated.
  # keep test minimal: check we get 2 rows with numeric total preserved.
  lines=$(wc -l < c80/out.jsonl)
  if [ "$lines" = 2 ]; then
    echo "PASS: c80 session → bucket (2 rows)"
  else
    FAIL "c80 expected 2 rows got $lines: $(cat c80/out.jsonl)"
  fi
else
  FAIL "c80 run: $(cat c80/stderr)"
fi

# --- c81: p95 then sort on p95 column asc ---
mkdir -p c81
cat > c81/events.csv <<'CSV'
ts,region,v
0,us,1
1,us,2
0,eu,10
1,eu,20
CSV
cat > c81/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    partition_by: [region]
    aggregates:
      - op: p95
        column: v
        into: p
    window_start_into: ws
    window_end_into: we
    allowed_lateness: 5
    on_late: include
  - type: sort
    keys:
      - column: p
        as: number
        order: asc
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c81; then
  # us: p95 of [1,2] = 1+0.95*(2-1)=1.95; eu: 10+0.95*(20-10)=19.5
  check_pass "c81 p95 then sort" "$(cat c81/out.jsonl)" '{"region":"us","ws":"0","we":"100","p":"1.95"}
{"region":"eu","ws":"0","we":"100","p":"19.5"}'
else
  FAIL "c81 run: $(cat c81/stderr)"
fi

# --- c82: distinct + p50 + stddev together ---
mkdir -p c82
cat > c82/events.csv <<'CSV'
ts,v
1,10
2,20
3,30
4,40
5,10
CSV
cat > c82/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: distinct
        column: v
        into: d
      - op: p50
        column: v
        into: med
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c82; then
  # distinct = 4 ("10","20","30","40"), p50: sorted [10,10,20,30,40], idx=4*0.5=2, v[2]=20
  # stddev: mean=22, sumsq=680, var=170, sd=sqrt(170)=13.03840481...
  # Round-9 stddev precision: 6 sig-digit 'g' format ⇒ "13.0384" (exact byte).
  check_pass "c82 distinct+p50+stddev together" "$(cat c82/out.jsonl)" \
    '{"ws":"0","we":"100","d":"4","med":"20","sd":"13.0384"}'
else
  FAIL "c82 run: $(cat c82/stderr)"
fi

# --- c83: session + emit_schema long ---
mkdir -p c83
cat > c83/events.csv <<'CSV'
ts,amount
1,5
2,7
50,11
CSV
cat > c83/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session: {gap: 20}
    aggregates:
      - op: sum
        column: amount
        into: total
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: metric
    metric_value_into: value
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c83; then
  check_pass "c83 session + long" "$(cat c83/out.jsonl)" '{"ws":"1","we":"2","metric":"total","value":"12"}
{"ws":"1","we":"2","metric":"n","value":"2"}
{"ws":"50","we":"50","metric":"total","value":"11"}
{"ws":"50","we":"50","metric":"n","value":"1"}'
else
  FAIL "c83 run: $(cat c83/stderr)"
fi

# --- c84: unknown op (rejects unknown aggregate) ---
mkdir -p c84
cat > c84/in.csv <<'CSV'
ts,v
1,1
CSV
cat > c84/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: median
        column: v
        into: m
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c84; then FAIL "c84 should have failed"; fi
check_grep "c84 unknown op" c84/stderr 'aggregates\[0\].op must be one of sum, count, avg, min, max, first, last, p50, p95, stddev, distinct'

# --- c85: stddev non-parseable abort ---
mkdir -p c85
cat > c85/in.csv <<'CSV'
ts,v
1,1
2,bad
CSV
cat > c85/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c85; then FAIL "c85 should have failed"; fi
check_grep "c85 stddev abort" c85/stderr 'flowctl: window: non-numeric value in aggregate column v at row 2'

# ======================================================================
# Round 9 hardening v2: emit_mode (closed_on_advance), out_order, stddev
# 6-sig-digit rendering, tightened boundary cases.
# ======================================================================

# --- c86: emit_mode closed_on_advance basic (3 tumble windows) ---
mkdir -p c86
cat > c86/events.csv <<'CSV'
ts,v
10,1
50,2
90,3
140,4
CSV
cat > c86/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 60, origin: 0}
    aggregates:
      - op: sum
        column: v
        into: s
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_mode: closed_on_advance
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c86; then
  # Windows: [0,60)={10,50}→s=3,n=2; [60,120)={90}→s=3,n=1; [120,180)={140}→s=4,n=1.
  # Stream ordering identical to end-of-input batch ordering in this case.
  check_pass "c86 emit_mode closed_on_advance basic" "$(cat c86/out.jsonl)" \
    '{"ws":"0","we":"60","s":"3","n":"2"}
{"ws":"60","we":"120","s":"3","n":"1"}
{"ws":"120","we":"180","s":"4","n":"1"}'
else
  FAIL "c86 run: $(cat c86/stderr)"
fi

# --- c87: emit_mode closed_on_advance with allowed_lateness=30 delays closure ---
mkdir -p c87
cat > c87/events.csv <<'CSV'
ts,v
10,1
65,2
100,3
CSV
cat > c87/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 60, origin: 0}
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_mode: closed_on_advance
    allowed_lateness: 30
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c87; then
  # With allowed_lateness=30: close when end < watermark-30.
  # ts=10: watermark=10. [0,60) end=60 < -20? no. No close.
  # ts=65: watermark=65. Threshold=35. [0,60) end=60 < 35? no. Still open.
  # ts=100: watermark=100. Threshold=70. [0,60) end=60 < 70? YES → close+emit.
  # EOI: flush [60,120) which has n=2 (records 65,100).
  check_pass "c87 emit_mode closed_on_advance + allowed_lateness" "$(cat c87/out.jsonl)" \
    '{"ws":"0","we":"60","n":"1"}
{"ws":"60","we":"120","n":"2"}'
else
  FAIL "c87 run: $(cat c87/stderr)"
fi

# --- c88: session + emit_mode closed_on_advance is a config error ---
mkdir -p c88
cat > c88/in.csv <<'CSV'
ts,v
1,1
CSV
cat > c88/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session: {gap: 10}
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_mode: closed_on_advance
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c88; then FAIL "c88 should have failed"; fi
check_grep "c88 session + closed_on_advance is error" c88/stderr 'emit_mode closed_on_advance is not compatible with session windows'

# --- c89: emit_mode bad value is a config error ---
mkdir -p c89
cat > c89/in.csv <<'CSV'
ts,v
1,1
CSV
cat > c89/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 10}
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_mode: streaming
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c89; then FAIL "c89 should have failed"; fi
check_grep "c89 emit_mode bad value" c89/stderr 'emit_mode must be batched_at_end or closed_on_advance'

# --- c90: on_late:include with closed_on_advance re-emits window ---
mkdir -p c90
cat > c90/events.csv <<'CSV'
ts,v
10,1
200,2
15,3
CSV
cat > c90/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 60, origin: 0}
    aggregates:
      - op: sum
        column: v
        into: s
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_mode: closed_on_advance
    allowed_lateness: 0
    on_late: include
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c90; then
  # ts=10: watermark=10. no close.
  # ts=200: watermark=200. threshold=200. [0,60) end=60<200 close+emit (s=1,n=1).
  #                                        [180,240) is current active window with v=2.
  # ts=15: late (15 < 200-0). on_late=include → folds into [0,60) which is closed. Re-emit replay with s=1+3=4, n=2.
  # EOI: flush [180,240) with s=2,n=1.
  check_pass "c90 on_late:include replays closed window" "$(cat c90/out.jsonl)" \
    '{"ws":"0","we":"60","s":"1","n":"1"}
{"ws":"0","we":"60","s":"4","n":"2"}
{"ws":"180","we":"240","s":"2","n":"1"}'
else
  FAIL "c90 run: $(cat c90/stderr)"
fi

# --- c91: emit_schema long with out_order aggregate-first ---
mkdir -p c91
cat > c91/events.csv <<'CSV'
ts,v
10,1
50,9
70,4
CSV
cat > c91/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 30}
    aggregates:
      - op: sum
        column: v
        into: s
      - op: count
        into: n
      - op: max
        column: v
        into: mx
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: metric
    metric_value_into: value
    out_order: aggregate-first
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c91; then
  # aggregate-first: all 's' rows (for 3 windows), then all 'n', then all 'mx'.
  check_pass "c91 long out_order aggregate-first" "$(cat c91/out.jsonl)" \
    '{"ws":"0","we":"30","metric":"s","value":"1"}
{"ws":"30","we":"60","metric":"s","value":"9"}
{"ws":"60","we":"90","metric":"s","value":"4"}
{"ws":"0","we":"30","metric":"n","value":"1"}
{"ws":"30","we":"60","metric":"n","value":"1"}
{"ws":"60","we":"90","metric":"n","value":"1"}
{"ws":"0","we":"30","metric":"mx","value":"1"}
{"ws":"30","we":"60","metric":"mx","value":"9"}
{"ws":"60","we":"90","metric":"mx","value":"4"}'
else
  FAIL "c91 run: $(cat c91/stderr)"
fi

# --- c92: emit_schema long with out_order metric-first (explicit default) ---
mkdir -p c92
cat > c92/events.csv <<'CSV'
ts,v
10,1
50,9
CSV
cat > c92/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 30}
    aggregates:
      - op: sum
        column: v
        into: s
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: metric
    metric_value_into: value
    out_order: metric-first
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c92; then
  check_pass "c92 long out_order metric-first" "$(cat c92/out.jsonl)" \
    '{"ws":"0","we":"30","metric":"s","value":"1"}
{"ws":"0","we":"30","metric":"n","value":"1"}
{"ws":"30","we":"60","metric":"s","value":"9"}
{"ws":"30","we":"60","metric":"n","value":"1"}'
else
  FAIL "c92 run: $(cat c92/stderr)"
fi

# --- c93: out_order with emit_schema wide is a config error ---
mkdir -p c93
cat > c93/in.csv <<'CSV'
ts,v
1,1
CSV
cat > c93/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 10}
    aggregates:
      - op: count
        into: n
    window_start_into: ws
    window_end_into: we
    out_order: metric-first
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c93; then FAIL "c93 should have failed"; fi
check_grep "c93 out_order on wide is error" c93/stderr 'out_order is only valid when emit_schema is long'

# --- c94: stddev 6-sig-digit rendering test (tight input) ---
mkdir -p c94
cat > c94/events.csv <<'CSV'
ts,v
1,1
2,2
3,4
CSV
cat > c94/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c94; then
  # n=3, mean=7/3=2.33333. deviations: (1-7/3)=−4/3, (2-7/3)=−1/3, (4-7/3)=5/3.
  # sumsq = 16/9+1/9+25/9 = 42/9. var = (42/9)/2 = 42/18 = 7/3 = 2.33333...
  # sd = sqrt(7/3) = 1.527525231... → 6-sig-digit: "1.52753"
  check_pass "c94 stddev 6-sig-digit rendering" "$(cat c94/out.jsonl)" \
    '{"ws":"0","we":"100","sd":"1.52753"}'
else
  FAIL "c94 run: $(cat c94/stderr)"
fi

# --- c95: stddev two-value irrational (1,5) → 2.82843 ---
mkdir -p c95
cat > c95/events.csv <<'CSV'
ts,v
1,1
2,5
CSV
cat > c95/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c95; then
  # n=2, mean=3, sumsq=(1-3)^2+(5-3)^2=4+4=8, var=8/1=8, sd=sqrt(8)=2.82842712...
  # 6-sig-digit: "2.82843"
  check_pass "c95 stddev 2-value irrational" "$(cat c95/out.jsonl)" \
    '{"ws":"0","we":"100","sd":"2.82843"}'
else
  FAIL "c95 run: $(cat c95/stderr)"
fi

# --- c96: stddev integer-result case (symmetric values yielding integer sd) ---
mkdir -p c96
cat > c96/events.csv <<'CSV'
ts,v
1,0
2,4
CSV
cat > c96/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 100}
    aggregates:
      - op: stddev
        column: v
        into: sd
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c96; then
  # n=2, mean=2, sumsq=4+4=8, var=8, sd=sqrt(8)=2.82842712...
  # Note: there's no 2-value input where sample variance is a perfect square integer with sample variance
  # formula (ddof=1). sqrt(8) → 2.82843 (6-sig-digit).
  check_pass "c96 stddev exact nonzero" "$(cat c96/out.jsonl)" \
    '{"ws":"0","we":"100","sd":"2.82843"}'
else
  FAIL "c96 run: $(cat c96/stderr)"
fi

# --- c97: session + emit_schema long (single partition, two windows) ---
mkdir -p c97
cat > c97/events.csv <<'CSV'
ts,v
1,3
2,5
50,9
CSV
cat > c97/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session: {gap: 20}
    aggregates:
      - op: sum
        column: v
        into: s
      - op: max
        column: v
        into: mx
    window_start_into: ws
    window_end_into: we
    emit_schema: long
    metric_name_into: metric
    metric_value_into: value
    out_order: aggregate-first
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c97; then
  # Sessions: [1,2]={3,5}, [50,50]={9}. aggregate-first → all 's' rows then all 'mx' rows.
  check_pass "c97 session + long aggregate-first" "$(cat c97/out.jsonl)" \
    '{"ws":"1","we":"2","metric":"s","value":"8"}
{"ws":"50","we":"50","metric":"s","value":"9"}
{"ws":"1","we":"2","metric":"mx","value":"5"}
{"ws":"50","we":"50","metric":"mx","value":"9"}'
else
  FAIL "c97 run: $(cat c97/stderr)"
fi

# --- c98: closed_on_advance with p50 and p95 ---
mkdir -p c98
cat > c98/events.csv <<'CSV'
ts,v
0,1
10,2
20,3
30,4
40,5
60,10
CSV
cat > c98/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 50, origin: 0}
    aggregates:
      - op: p50
        column: v
        into: med
      - op: p95
        column: v
        into: p95
    window_start_into: ws
    window_end_into: we
    emit_mode: closed_on_advance
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c98; then
  # window [0,50): values [1,2,3,4,5]. p50: idx=4*0.5=2 → v[2]=3. p95: idx=4*0.95=3.8, lo=3, hi=4, frac=0.8; 4+0.8*(5-4)=4.8.
  # ts=60 → close [0,50) emit. [50,100): values [10]. n=1 → p50/p95 = 10.
  check_pass "c98 closed_on_advance + p50/p95" "$(cat c98/out.jsonl)" \
    '{"ws":"0","we":"50","med":"3","p95":"4.8"}
{"ws":"50","we":"100","med":"10","p95":"10"}'
else
  FAIL "c98 run: $(cat c98/stderr)"
fi

# --- c99: closed_on_advance + partition_by (two partitions close together) ---
mkdir -p c99
cat > c99/events.csv <<'CSV'
ts,region,v
10,us,1
20,eu,10
30,us,2
100,us,5
CSV
cat > c99/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      tumble: {size: 60, origin: 0}
    partition_by: [region]
    aggregates:
      - op: sum
        column: v
        into: s
    window_start_into: ws
    window_end_into: we
    emit_mode: closed_on_advance
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c99; then
  # ts=10: open us [0,60) with v=1. watermark=10.
  # ts=20: open eu [0,60) with v=10. watermark=20.
  # ts=30: us [0,60) v=1+2=3. watermark=30.
  # ts=100: open us [60,120) v=5. watermark=100. Threshold=100. Close all with end<100:
  #   us[0,60) end=60<100 close. eu[0,60) end=60<100 close.
  #   Ordering: same (start,end) ⇒ partition byte-lex: eu < us → eu first.
  # EOI: flush us[60,120).
  check_pass "c99 closed_on_advance + partition ordering" "$(cat c99/out.jsonl)" \
    '{"region":"eu","ws":"0","we":"60","s":"10"}
{"region":"us","ws":"0","we":"60","s":"3"}
{"region":"us","ws":"60","we":"120","s":"5"}'
else
  FAIL "c99 run: $(cat c99/stderr)"
fi

# --- c100: 3-session max_duration boundary exact landing ---
mkdir -p c100
cat > c100/events.csv <<'CSV'
ts,v
0,1
50,2
100,3
150,4
200,5
CSV
cat > c100/pipe.yaml <<'YAML'
input:
  path: events.csv
  format: csv
stages:
  - type: window
    time_column: ts
    time_format: unix_seconds
    window:
      session:
        gap: 60
        max_duration: 100
    aggregates:
      - op: count
        into: n
      - op: sum
        column: v
        into: s
    window_start_into: ws
    window_end_into: we
output: {path: out.jsonl, format: jsonl}
YAML
if run_ok c100; then
  # t=0 open [0,0].
  # t=50: gap=50<=60, extend [0,50]. t-start=50<100.
  # t=100: gap=50<=60. t-start=100>=100 force-close at 0+100=100. n=2,s=3. Open new at t=100.
  # t=150: gap=50<=60. t-start=50<100 extend [100,150]. n=2.
  # t=200: gap=50<=60. t-start=100>=100 force-close at 100+100=200. n=2,s=5 (v=3+v=4). Open new [200,200].
  # EOI: flush [200,200] n=1,s=5.
  check_pass "c100 3-session max_duration boundary" "$(cat c100/out.jsonl)" \
    '{"ws":"0","we":"100","n":"2","s":"3"}
{"ws":"100","we":"200","n":"2","s":"7"}
{"ws":"200","we":"200","n":"1","s":"5"}'
else
  FAIL "c100 run: $(cat c100/stderr)"
fi

# --- Final ---
if [ "$ALL_OK" -eq 1 ]; then
  echo PASS
  echo 1 > /logs/verifier/reward.txt
  exit 0
else
  echo FAIL
  echo 0 > /logs/verifier/reward.txt
  exit 0
fi
