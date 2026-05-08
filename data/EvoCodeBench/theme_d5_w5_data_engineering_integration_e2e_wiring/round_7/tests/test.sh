#!/bin/bash
# Round 7 cumulative tests: regression + new unpivot stage.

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

# --- Case 1: csv identity regression (round 1) ---
mkdir -p c1
cat > c1/in.csv <<'CSV'
id,name
1,alpha
2,beta
CSV
cat > c1/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c1; then
  EXPECTED='{"id":"1","name":"alpha"}
{"id":"2","name":"beta"}'
  check_pass "c1 csv identity" "$(cat c1/out.jsonl)" "$EXPECTED"
else
  FAIL "c1 run: $(cat c1/stderr)"
fi

# --- Case 2: group regression (round 2/6) ---
mkdir -p c2
cat > c2/in.csv <<'CSV'
region,amount
NA,10
NA,20
EU,5
CSV
cat > c2/pipe.yaml <<'YAML'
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
if run_ok c2; then
  EXPECTED='{"region":"NA","total":"30"}
{"region":"EU","total":"5"}'
  check_pass "c2 group regression" "$(cat c2/out.jsonl)" "$EXPECTED"
else
  FAIL "c2 run: $(cat c2/stderr)"
fi

# --- Case 3: pivot regression (round 6) ---
mkdir -p c3
cat > c3/in.csv <<'CSV'
region,q,amount
NA,Q1,10
NA,Q2,20
EU,Q1,5
CSV
cat > c3/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: q
    values: amount
    as: number
    agg: sum
    fill: "0"
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c3; then
  EXPECTED='{"region":"NA","Q1":"10","Q2":"20"}
{"region":"EU","Q1":"5","Q2":"0"}'
  check_pass "c3 pivot regression" "$(cat c3/out.jsonl)" "$EXPECTED"
else
  FAIL "c3 run: $(cat c3/stderr)"
fi

# --- Case 4: unpivot basic measures list (README example) ---
mkdir -p c4
cat > c4/wide.csv <<'CSV'
region,customer,q_Q1,q_Q2,q_Q3
NA,alice,100,200,
NA,bob,50,,
EU,carol,75,25,10
CSV
cat > c4/pipe.yaml <<'YAML'
input:
  path: wide.csv
  format: csv
stages:
  - type: unpivot
    id: [region, customer]
    measures: [q_Q1, q_Q2, q_Q3]
    variable: quarter
    value: amount
    variable_strip_prefix: q_
    drop_empty: true
    value_type: number
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c4; then
  EXPECTED='{"region":"NA","customer":"alice","quarter":"Q1","amount":"100"}
{"region":"NA","customer":"alice","quarter":"Q2","amount":"200"}
{"region":"NA","customer":"bob","quarter":"Q1","amount":"50"}
{"region":"EU","customer":"carol","quarter":"Q1","amount":"75"}
{"region":"EU","customer":"carol","quarter":"Q2","amount":"25"}
{"region":"EU","customer":"carol","quarter":"Q3","amount":"10"}'
  check_pass "c4 unpivot basic" "$(cat c4/out.jsonl)" "$EXPECTED"
else
  FAIL "c4 run: $(cat c4/stderr)"
fi

# --- Case 5: unpivot keep_empty (default) ---
mkdir -p c5
cat > c5/in.csv <<'CSV'
region,q_Q1,q_Q2
NA,10,
EU,,5
CSV
cat > c5/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: quarter
    value: amount
    variable_strip_prefix: q_
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c5; then
  EXPECTED='{"region":"NA","quarter":"Q1","amount":"10"}
{"region":"NA","quarter":"Q2","amount":""}
{"region":"EU","quarter":"Q1","amount":""}
{"region":"EU","quarter":"Q2","amount":"5"}'
  check_pass "c5 keep_empty" "$(cat c5/out.jsonl)" "$EXPECTED"
else
  FAIL "c5 run: $(cat c5/stderr)"
fi

# --- Case 6: on_missing: skip ---
mkdir -p c6
cat > c6/in.ndjson <<'JSON'
{"region":"NA","q_Q1":"10","q_Q2":"20"}
{"region":"EU","q_Q1":"5"}
JSON
cat > c6/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: quarter
    value: amount
    variable_strip_prefix: q_
    on_missing: skip
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c6; then
  EXPECTED='{"region":"NA","quarter":"Q1","amount":"10"}
{"region":"NA","quarter":"Q2","amount":"20"}
{"region":"EU","quarter":"Q1","amount":"5"}'
  check_pass "c6 on_missing skip" "$(cat c6/out.jsonl)" "$EXPECTED"
else
  FAIL "c6 run: $(cat c6/stderr)"
fi

# --- Case 7: on_missing: error ---
mkdir -p c7
cat > c7/in.ndjson <<'JSON'
{"region":"NA","q_Q1":"10","q_Q2":"20"}
{"region":"EU","q_Q1":"5"}
JSON
cat > c7/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: quarter
    value: amount
    on_missing: error
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c7/pipe.yaml >c7/stdout 2>c7/stderr
if [ $? -eq 0 ]; then FAIL "c7 should abort"; else
  check_grep "c7 on_missing error msg" c7/stderr 'unpivot: missing measure column q_Q2 at row 2'
fi

# --- Case 8: measures_match prefix ---
mkdir -p c8
cat > c8/in.csv <<'CSV'
region,q_Q1,q_Q2,sales_H1
NA,10,20,30
CSV
cat > c8/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      prefix: q_
    variable: quarter
    value: amount
    variable_strip_prefix: q_
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c8; then
  EXPECTED='{"region":"NA","quarter":"Q1","amount":"10"}
{"region":"NA","quarter":"Q2","amount":"20"}'
  check_pass "c8 measures_match prefix" "$(cat c8/out.jsonl)" "$EXPECTED"
else
  FAIL "c8 run: $(cat c8/stderr)"
fi

# --- Case 9: measures_match suffix ---
mkdir -p c9
cat > c9/in.csv <<'CSV'
region,q1_amt,q2_amt,other
NA,10,20,99
CSV
cat > c9/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      suffix: _amt
    variable: quarter
    value: amount
    variable_strip_suffix: _amt
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c9; then
  EXPECTED='{"region":"NA","quarter":"q1","amount":"10"}
{"region":"NA","quarter":"q2","amount":"20"}'
  check_pass "c9 measures_match suffix" "$(cat c9/out.jsonl)" "$EXPECTED"
else
  FAIL "c9 run: $(cat c9/stderr)"
fi

# --- Case 10: measures_match regex ---
mkdir -p c10
cat > c10/in.csv <<'CSV'
region,Q1,Q2,H1,H2,note
NA,10,20,30,40,abc
CSV
cat > c10/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^(Q[0-9]+|H[12])$'
    variable: period
    value: amount
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c10; then
  EXPECTED='{"region":"NA","period":"Q1","amount":"10"}
{"region":"NA","period":"Q2","amount":"20"}
{"region":"NA","period":"H1","amount":"30"}
{"region":"NA","period":"H2","amount":"40"}'
  check_pass "c10 regex" "$(cat c10/out.jsonl)" "$EXPECTED"
else
  FAIL "c10 run: $(cat c10/stderr)"
fi

# --- Case 11: measures_match exclude ---
mkdir -p c11
cat > c11/in.csv <<'CSV'
region,q_Q1,q_Q2,q_meta
NA,10,20,999
CSV
cat > c11/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      prefix: q_
    exclude: [q_meta]
    variable: quarter
    value: amount
    variable_strip_prefix: q_
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c11; then
  EXPECTED='{"region":"NA","quarter":"Q1","amount":"10"}
{"region":"NA","quarter":"Q2","amount":"20"}'
  check_pass "c11 exclude" "$(cat c11/out.jsonl)" "$EXPECTED"
else
  FAIL "c11 run: $(cat c11/stderr)"
fi

# --- Case 12: variable_strip_prefix and suffix combined ---
mkdir -p c12
cat > c12/in.csv <<'CSV'
region,m_q1_amt,m_q2_amt
NA,1,2
CSV
cat > c12/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [m_q1_amt, m_q2_amt]
    variable: k
    value: v
    variable_strip_prefix: m_
    variable_strip_suffix: _amt
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c12; then
  EXPECTED='{"region":"NA","k":"q1","v":"1"}
{"region":"NA","k":"q2","v":"2"}'
  check_pass "c12 strip prefix+suffix" "$(cat c12/out.jsonl)" "$EXPECTED"
else
  FAIL "c12 run: $(cat c12/stderr)"
fi

# --- Case 13: drop_empty ---
mkdir -p c13
cat > c13/in.csv <<'CSV'
region,q_Q1,q_Q2,q_Q3
NA,10,,30
CSV
cat > c13/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2, q_Q3]
    variable: q
    value: v
    variable_strip_prefix: q_
    drop_empty: true
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c13; then
  EXPECTED='{"region":"NA","q":"Q1","v":"10"}
{"region":"NA","q":"Q3","v":"30"}'
  check_pass "c13 drop_empty" "$(cat c13/out.jsonl)" "$EXPECTED"
else
  FAIL "c13 run: $(cat c13/stderr)"
fi

# --- Case 14: type: number formats ints (drop .0) ---
mkdir -p c14
cat > c14/in.csv <<'CSV'
region,q_Q1,q_Q2
NA,10.0,2.5
CSV
cat > c14/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: q
    value: v
    variable_strip_prefix: q_
    value_type: number
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c14; then
  EXPECTED='{"region":"NA","q":"Q1","v":"10"}
{"region":"NA","q":"Q2","v":"2.5"}'
  check_pass "c14 type number" "$(cat c14/out.jsonl)" "$EXPECTED"
else
  FAIL "c14 run: $(cat c14/stderr)"
fi

# --- Case 15: type: number non-parseable → abort ---
mkdir -p c15
cat > c15/in.csv <<'CSV'
region,q_Q1,q_Q2
NA,10,xyz
CSV
cat > c15/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: q
    value: v
    value_type: number
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c15/pipe.yaml >c15/stdout 2>c15/stderr
if [ $? -eq 0 ]; then FAIL "c15 should abort"; else
  check_grep "c15 non-numeric err" c15/stderr 'unpivot: non-numeric value in measure q_Q2 at row 1'
fi

# --- Case 16: type: string = pass ---
mkdir -p c16
cat > c16/in.csv <<'CSV'
region,k1,k2
NA,abc,10.0
CSV
cat > c16/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [k1, k2]
    variable: k
    value: v
    value_type: string
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c16; then
  EXPECTED='{"region":"NA","k":"k1","v":"abc"}
{"region":"NA","k":"k2","v":"10.0"}'
  check_pass "c16 type string (pass)" "$(cat c16/out.jsonl)" "$EXPECTED"
else
  FAIL "c16 run: $(cat c16/stderr)"
fi

# --- Case 17: sort: measure (declared) ---
mkdir -p c17
cat > c17/in.csv <<'CSV'
region,q_Q3,q_Q1,q_Q2
NA,30,10,20
CSV
cat > c17/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2, q_Q3]
    variable: q
    value: v
    variable_strip_prefix: q_
    sort: measure
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c17; then
  EXPECTED='{"region":"NA","q":"Q1","v":"10"}
{"region":"NA","q":"Q2","v":"20"}
{"region":"NA","q":"Q3","v":"30"}'
  check_pass "c17 sort measure declared" "$(cat c17/out.jsonl)" "$EXPECTED"
else
  FAIL "c17 run: $(cat c17/stderr)"
fi

# --- Case 18: sort: input follows column header order ---
mkdir -p c18
cat > c18/in.csv <<'CSV'
region,q_Q3,q_Q1,q_Q2
NA,30,10,20
CSV
cat > c18/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2, q_Q3]
    variable: q
    value: v
    variable_strip_prefix: q_
    sort: input
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c18; then
  EXPECTED='{"region":"NA","q":"Q3","v":"30"}
{"region":"NA","q":"Q1","v":"10"}
{"region":"NA","q":"Q2","v":"20"}'
  check_pass "c18 sort input" "$(cat c18/out.jsonl)" "$EXPECTED"
else
  FAIL "c18 run: $(cat c18/stderr)"
fi

# --- Case 19: NDJSON per-record key order ---
mkdir -p c19
cat > c19/in.ndjson <<'JSON'
{"region":"NA","q_Q2":"20","q_Q1":"10"}
{"region":"EU","q_Q1":"5","q_Q2":"15"}
JSON
cat > c19/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: q
    value: v
    variable_strip_prefix: q_
    sort: input
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c19; then
  EXPECTED='{"region":"NA","q":"Q2","v":"20"}
{"region":"NA","q":"Q1","v":"10"}
{"region":"EU","q":"Q1","v":"5"}
{"region":"EU","q":"Q2","v":"15"}'
  check_pass "c19 ndjson per-record order" "$(cat c19/out.jsonl)" "$EXPECTED"
else
  FAIL "c19 run: $(cat c19/stderr)"
fi

# --- Case 20: missing id columns treated as "" ---
mkdir -p c20
cat > c20/in.ndjson <<'JSON'
{"region":"NA","q_Q1":"10"}
{"q_Q1":"5"}
JSON
cat > c20/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1]
    variable: q
    value: v
    variable_strip_prefix: q_
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c20; then
  EXPECTED='{"region":"NA","q":"Q1","v":"10"}
{"region":"","q":"Q1","v":"5"}'
  check_pass "c20 missing id" "$(cat c20/out.jsonl)" "$EXPECTED"
else
  FAIL "c20 run: $(cat c20/stderr)"
fi

# --- Case 21: pivot → unpivot round trip ---
mkdir -p c21
cat > c21/in.csv <<'CSV'
region,q,amount
NA,Q1,10
NA,Q2,20
EU,Q1,5
EU,Q2,15
CSV
cat > c21/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: q
    values: amount
    as: number
    agg: sum
    fill: "0"
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^Q[0-9]+$'
    variable: q
    value: amount
    sort: measure
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c21; then
  EXPECTED='{"region":"NA","q":"Q1","amount":"10"}
{"region":"NA","q":"Q2","amount":"20"}
{"region":"EU","q":"Q1","amount":"5"}
{"region":"EU","q":"Q2","amount":"15"}'
  check_pass "c21 pivot -> unpivot" "$(cat c21/out.jsonl)" "$EXPECTED"
else
  FAIL "c21 run: $(cat c21/stderr)"
fi

# --- Case 22: unpivot → group ---
mkdir -p c22
cat > c22/in.csv <<'CSV'
region,q_Q1,q_Q2
NA,10,20
NA,5,15
EU,3,4
CSV
cat > c22/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2]
    variable: q
    value: v
    variable_strip_prefix: q_
    value_type: number
  - type: group
    by: [region]
    aggregates:
      - as: total
        op: sum
        column: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c22; then
  EXPECTED='{"region":"NA","total":"50"}
{"region":"EU","total":"7"}'
  check_pass "c22 unpivot -> group" "$(cat c22/out.jsonl)" "$EXPECTED"
else
  FAIL "c22 run: $(cat c22/stderr)"
fi

# --- Case 23: config error: missing id ---
mkdir -p c23
cat > c23/in.csv <<'CSV'
a,b
1,2
CSV
cat > c23/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    measures: [b]
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c23/pipe.yaml >c23/stdout 2>c23/stderr
if [ $? -eq 0 ]; then FAIL "c23 should abort"; else
  check_grep "c23 missing id" c23/stderr 'unpivot:.*id.*non-empty'
fi

# --- Case 24: config error: both measures and measures_match ---
mkdir -p c24
cat > c24/in.csv <<'CSV'
a,b
1,2
CSV
cat > c24/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b]
    measures_match:
      prefix: b
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c24/pipe.yaml >c24/stdout 2>c24/stderr
if [ $? -eq 0 ]; then FAIL "c24 should abort"; else
  check_grep "c24 both" c24/stderr 'unpivot:.*exactly one.*measures'
fi

# --- Case 25: config error: neither measures nor measures_match ---
mkdir -p c25
cat > c25/in.csv <<'CSV'
a,b
1,2
CSV
cat > c25/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c25/pipe.yaml >c25/stdout 2>c25/stderr
if [ $? -eq 0 ]; then FAIL "c25 should abort"; else
  check_grep "c25 neither" c25/stderr 'unpivot:.*exactly one.*measures'
fi

# --- Case 26: config error: duplicate id ---
mkdir -p c26
cat > c26/in.csv <<'CSV'
a,b
1,2
CSV
cat > c26/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a, a]
    measures: [b]
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c26/pipe.yaml >c26/stdout 2>c26/stderr
if [ $? -eq 0 ]; then FAIL "c26 should abort"; else
  check_grep "c26 dup id" c26/stderr 'unpivot:.*(duplicate|duplicat).*(a|column)'
fi

# --- Case 27: config error: duplicate measures ---
mkdir -p c27
cat > c27/in.csv <<'CSV'
a,b
1,2
CSV
cat > c27/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b, b]
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c27/pipe.yaml >c27/stdout 2>c27/stderr
if [ $? -eq 0 ]; then FAIL "c27 should abort"; else
  check_grep "c27 dup measures" c27/stderr 'unpivot:.*measures.*duplicate'
fi

# --- Case 28: config error: bad on_missing ---
mkdir -p c28
cat > c28/in.csv <<'CSV'
a,b
1,2
CSV
cat > c28/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b]
    variable: k
    value: v
    on_missing: bogus
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c28/pipe.yaml >c28/stdout 2>c28/stderr
if [ $? -eq 0 ]; then FAIL "c28 should abort"; else
  check_grep "c28 bad on_missing" c28/stderr 'unpivot:.*on_missing'
fi

# --- Case 29: config error: bad sort ---
mkdir -p c29
cat > c29/in.csv <<'CSV'
a,b
1,2
CSV
cat > c29/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b]
    variable: k
    value: v
    sort: bogus
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c29/pipe.yaml >c29/stdout 2>c29/stderr
if [ $? -eq 0 ]; then FAIL "c29 should abort"; else
  check_grep "c29 bad sort" c29/stderr 'unpivot:.*sort'
fi

# --- Case 30: config error: invalid regex ---
mkdir -p c30
cat > c30/in.csv <<'CSV'
a,b
1,2
CSV
cat > c30/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures_match:
      regex: "[unclosed"
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c30/pipe.yaml >c30/stdout 2>c30/stderr
if [ $? -eq 0 ]; then FAIL "c30 should abort"; else
  check_grep "c30 bad regex" c30/stderr 'unpivot:.*regex.*invalid'
fi

# --- Case 31: config error: unknown field ---
mkdir -p c31
cat > c31/in.csv <<'CSV'
a,b
1,2
CSV
cat > c31/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b]
    variable: k
    value: v
    bogus_field: 1
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c31/pipe.yaml >c31/stdout 2>c31/stderr
if [ $? -eq 0 ]; then FAIL "c31 should abort"; else
  check_grep "c31 unknown field" c31/stderr 'unpivot:.*unknown.*bogus_field'
fi

# --- Case 32: config error: exclude with measures ---
mkdir -p c32
cat > c32/in.csv <<'CSV'
a,b,c
1,2,3
CSV
cat > c32/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b]
    exclude: [c]
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c32/pipe.yaml >c32/stdout 2>c32/stderr
if [ $? -eq 0 ]; then FAIL "c32 should abort"; else
  check_grep "c32 exclude with measures" c32/stderr 'unpivot:.*exclude.*measures_match'
fi

# --- Case 33: config error: column appears in both id and measures ---
mkdir -p c33
cat > c33/in.csv <<'CSV'
a,b
1,2
CSV
cat > c33/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [a, b]
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c33/pipe.yaml >c33/stdout 2>c33/stderr
if [ $? -eq 0 ]; then FAIL "c33 should abort"; else
  check_grep "c33 id+measures collide" c33/stderr 'unpivot:.*(both id and measures|a.*id.*measures)'
fi

# --- Case 34: config error: variable collides with id ---
mkdir -p c34
cat > c34/in.csv <<'CSV'
a,b
1,2
CSV
cat > c34/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures: [b]
    variable: a
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c34/pipe.yaml >c34/stdout 2>c34/stderr
if [ $? -eq 0 ]; then FAIL "c34 should abort"; else
  check_grep "c34 var collides id" c34/stderr 'unpivot:.*variable.*(differ|id|value)'
fi

# --- Case 35: empty regex selector ---
mkdir -p c35
cat > c35/in.csv <<'CSV'
a,b
1,2
CSV
cat > c35/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [a]
    measures_match:
      regex: ""
    variable: k
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c35/pipe.yaml >c35/stdout 2>c35/stderr
if [ $? -eq 0 ]; then FAIL "c35 should abort"; else
  check_grep "c35 empty regex selector" c35/stderr 'unpivot:.*measures_match.*(regex|non-empty)'
fi

# --- Case 36: records with no measures emit nothing ---
mkdir -p c36
cat > c36/in.ndjson <<'JSON'
{"region":"NA","q_Q1":"10"}
{"region":"EU","other":"x"}
JSON
cat > c36/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: unpivot
    id: [region]
    measures_match:
      prefix: q_
    variable: q
    value: v
    variable_strip_prefix: q_
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c36; then
  EXPECTED='{"region":"NA","q":"Q1","v":"10"}'
  check_pass "c36 no matches emit nothing" "$(cat c36/out.jsonl)" "$EXPECTED"
else
  FAIL "c36 run: $(cat c36/stderr)"
fi

# --- Case 37: drop_empty with type: number and absent vs 0 ---
mkdir -p c37
cat > c37/in.csv <<'CSV'
region,q_Q1,q_Q2,q_Q3
NA,0,,7
CSV
cat > c37/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [q_Q1, q_Q2, q_Q3]
    variable: q
    value: v
    variable_strip_prefix: q_
    value_type: number
    drop_empty: true
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c37; then
  # Q1 is 0 -> "0" (not dropped), Q2 empty -> "" -> dropped, Q3 -> "7"
  EXPECTED='{"region":"NA","q":"Q1","v":"0"}
{"region":"NA","q":"Q3","v":"7"}'
  check_pass "c37 drop_empty+number" "$(cat c37/out.jsonl)" "$EXPECTED"
else
  FAIL "c37 run: $(cat c37/stderr)"
fi

# --- Case 38: axes basic — two-axis split via regex capture groups ---
mkdir -p c38
cat > c38/in.csv <<'CSV'
region,q_Q1_usd,q_Q1_eur,q_Q2_usd,q_Q2_eur
NA,100,90,200,180
EU,75,70,25,22
CSV
cat > c38/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^q_(Q[0-9]+)_(usd|eur)$'
    axes:
      - {name: period, group: 1}
      - {name: currency, group: 2}
    value: amount
    value_type: number
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c38; then
  EXPECTED='{"region":"NA","period":"Q1","currency":"usd","amount":"100"}
{"region":"NA","period":"Q1","currency":"eur","amount":"90"}
{"region":"NA","period":"Q2","currency":"usd","amount":"200"}
{"region":"NA","period":"Q2","currency":"eur","amount":"180"}
{"region":"EU","period":"Q1","currency":"usd","amount":"75"}
{"region":"EU","period":"Q1","currency":"eur","amount":"70"}
{"region":"EU","period":"Q2","currency":"usd","amount":"25"}
{"region":"EU","period":"Q2","currency":"eur","amount":"22"}'
  check_pass "c38 axes basic" "$(cat c38/out.jsonl)" "$EXPECTED"
else
  FAIL "c38 run: $(cat c38/stderr)"
fi

# --- Case 39: axes followed by group across one axis ---
mkdir -p c39
cp c38/in.csv c39/in.csv
cat > c39/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^q_(Q[0-9]+)_(usd|eur)$'
    axes:
      - {name: period, group: 1}
      - {name: currency, group: 2}
    value: amount
    value_type: number
  - type: group
    by: [region, currency]
    aggregates:
      - as: total
        op: sum
        column: amount
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c39; then
  # NA usd = 100+200=300; NA eur = 90+180=270; EU usd = 75+25=100; EU eur = 70+22=92
  EXPECTED='{"region":"NA","currency":"usd","total":"300"}
{"region":"NA","currency":"eur","total":"270"}
{"region":"EU","currency":"usd","total":"100"}
{"region":"EU","currency":"eur","total":"92"}'
  check_pass "c39 axes+group" "$(cat c39/out.jsonl)" "$EXPECTED"
else
  FAIL "c39 run: $(cat c39/stderr)"
fi

# --- Case 40: axes with single group (sanity, axes=1) ---
mkdir -p c40
cat > c40/in.csv <<'CSV'
region,m_alpha,m_beta
NA,1,2
CSV
cat > c40/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: metric, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c40; then
  EXPECTED='{"region":"NA","metric":"alpha","v":"1"}
{"region":"NA","metric":"beta","v":"2"}'
  check_pass "c40 axes single" "$(cat c40/out.jsonl)" "$EXPECTED"
else
  FAIL "c40 run: $(cat c40/stderr)"
fi

# --- Case 41: config error — variable AND axes both supplied ---
mkdir -p c41
cp c40/in.csv c41/in.csv
cat > c41/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    variable: q
    axes:
      - {name: metric, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c41; then
  FAIL "c41 should have failed"
fi
if grep -E -q 'unpivot:.*(variable.*axes|axes.*variable).*(mutual|exclusive)' c41/stderr; then
  check_pass "c41 var+axes error" "ok" "ok"
else
  FAIL "c41 wrong error: $(cat c41/stderr)"
fi

# --- Case 42: config error — neither variable nor axes ---
mkdir -p c42
cp c40/in.csv c42/in.csv
cat > c42/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c42; then
  FAIL "c42 should have failed"
fi
if grep -E -q 'unpivot:.*(variable|axes).*required' c42/stderr; then
  check_pass "c42 neither" "ok" "ok"
else
  FAIL "c42 wrong error: $(cat c42/stderr)"
fi

# --- Case 43: config error — axes with measures (not measures_match) ---
mkdir -p c43
cp c40/in.csv c43/in.csv
cat > c43/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: [m_alpha, m_beta]
    axes:
      - {name: metric, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c43; then
  FAIL "c43 should have failed"
fi
if grep -E -q 'unpivot:.*axes.*(requires|measures_match|regex)' c43/stderr; then
  check_pass "c43 axes-with-measures" "ok" "ok"
else
  FAIL "c43 wrong error: $(cat c43/stderr)"
fi

# --- Case 44: config error — axes with measures_match but no regex ---
mkdir -p c44
cp c40/in.csv c44/in.csv
cat > c44/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      prefix: m_
    axes:
      - {name: metric, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c44; then
  FAIL "c44 should have failed"
fi
if grep -E -q 'unpivot:.*axes.*(requires|regex)' c44/stderr; then
  check_pass "c44 axes-no-regex" "ok" "ok"
else
  FAIL "c44 wrong error: $(cat c44/stderr)"
fi

# --- Case 45: config error — axis group exceeds capture group count ---
mkdir -p c45
cp c40/in.csv c45/in.csv
cat > c45/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: a, group: 2}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c45; then
  FAIL "c45 should have failed"
fi
if grep -E -q 'unpivot:.*ax(is|es).*group.*exceeds' c45/stderr; then
  check_pass "c45 group-exceeds" "ok" "ok"
else
  FAIL "c45 wrong error: $(cat c45/stderr)"
fi

# --- Case 46: config error — axis group < 1 ---
mkdir -p c46
cp c40/in.csv c46/in.csv
cat > c46/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: a, group: 0}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c46; then
  FAIL "c46 should have failed"
fi
if grep -E -q 'unpivot:.*ax(is|es).*group.*(positive|>= *1|must be at least 1)' c46/stderr; then
  check_pass "c46 group<1" "ok" "ok"
else
  FAIL "c46 wrong error: $(cat c46/stderr)"
fi

# --- Case 47: config error — duplicate axis names ---
mkdir -p c47
cp c40/in.csv c47/in.csv
cat > c47/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: a, group: 1}
      - {name: a, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c47; then
  FAIL "c47 should have failed"
fi
if grep -E -q 'unpivot:.*axes.*duplicate.*a' c47/stderr; then
  check_pass "c47 dup-axis-name" "ok" "ok"
else
  FAIL "c47 wrong error: $(cat c47/stderr)"
fi

# --- Case 48: config error — axis name collides with id ---
mkdir -p c48
cp c40/in.csv c48/in.csv
cat > c48/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: region, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c48; then
  FAIL "c48 should have failed"
fi
if grep -E -q 'unpivot:.*ax(is|es).*region.*(differ|id|value|collide|conflict)' c48/stderr; then
  check_pass "c48 axis=id" "ok" "ok"
else
  FAIL "c48 wrong error: $(cat c48/stderr)"
fi

# --- Case 49: axes + on_missing keep_empty (NDJSON; second record lacks one measure) ---
mkdir -p c49
cat > c49/in.ndjson <<'JSON'
{"region":"NA","m_alpha":"1","m_beta":"2"}
{"region":"EU","m_alpha":"3"}
JSON
cat > c49/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: metric, group: 1}
    value: v
    sort: measure
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c49; then
  # First-seen across stream: m_alpha, m_beta. Sort: measure → first present, then absent in same order.
  # Record 1: alpha=1, beta=2. Record 2: alpha=3 present, beta absent (keep_empty).
  EXPECTED='{"region":"NA","metric":"alpha","v":"1"}
{"region":"NA","metric":"beta","v":"2"}
{"region":"EU","metric":"alpha","v":"3"}
{"region":"EU","metric":"beta","v":""}'
  check_pass "c49 axes+keep_empty" "$(cat c49/out.jsonl)" "$EXPECTED"
else
  FAIL "c49 run: $(cat c49/stderr)"
fi

# --- Case 50: axes with shared group (two axes referencing group 1) ---
mkdir -p c50
cat > c50/in.csv <<'CSV'
region,m_x,m_y
NA,7,8
CSV
cat > c50/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: a, group: 1}
      - {name: b, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c50; then
  EXPECTED='{"region":"NA","a":"x","b":"x","v":"7"}
{"region":"NA","a":"y","b":"y","v":"8"}'
  check_pass "c50 axes shared group" "$(cat c50/out.jsonl)" "$EXPECTED"
else
  FAIL "c50 run: $(cat c50/stderr)"
fi

# --- Case 51: config error — unknown key in axis spec ---
mkdir -p c51
cat > c51/in.csv <<'CSV'
region,m_x
NA,1
CSV
cat > c51/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: p, group: 1, extra: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c51; then
  FAIL "c51 should have failed"
fi
if grep -E -q 'unpivot:.*unknown.*extra' c51/stderr; then
  check_pass "c51 unknown axis key" "ok" "ok"
else
  FAIL "c51 wrong error: $(cat c51/stderr)"
fi

# --- Case 52: config error — empty axes list ---
mkdir -p c52
cp c51/in.csv c52/in.csv
cat > c52/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes: []
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c52; then
  FAIL "c52 should have failed"
fi
if grep -E -q 'unpivot:.*axes.*non-empty' c52/stderr; then
  check_pass "c52 empty axes" "ok" "ok"
else
  FAIL "c52 wrong error: $(cat c52/stderr)"
fi

# --- Case 53: config error — axis name equals value ---
mkdir -p c53
cp c51/in.csv c53/in.csv
cat > c53/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^m_(.+)$'
    axes:
      - {name: v, group: 1}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c53; then
  FAIL "c53 should have failed"
fi
if grep -E -q 'unpivot:.*ax(is|es).*v.*(differ|id|value|collide|conflict)' c53/stderr; then
  check_pass "c53 axis=value" "ok" "ok"
else
  FAIL "c53 wrong error: $(cat c53/stderr)"
fi

# --- Case 54: axes — non-participating capture group → empty axis cell ---
mkdir -p c54
cat > c54/in.csv <<'CSV'
region,a_X,b_Y
NA,7,8
CSV
cat > c54/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures_match:
      regex: '^(?:a_(X)|b_(Y))$'
    axes:
      - {name: x, group: 1}
      - {name: y, group: 2}
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c54; then
  EXPECTED='{"region":"NA","x":"X","y":"","v":"7"}
{"region":"NA","x":"","y":"Y","v":"8"}'
  check_pass "c54 non-participating group" "$(cat c54/out.jsonl)" "$EXPECTED"
else
  FAIL "c54 run: $(cat c54/stderr)"
fi

# --- Case 55: config error — empty measures list ---
mkdir -p c55
cp c51/in.csv c55/in.csv
cat > c55/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: unpivot
    id: [region]
    measures: []
    variable: q
    value: v
output:
  path: out.jsonl
  format: jsonl
YAML
if run_ok c55; then
  FAIL "c55 should have failed"
fi
if grep -E -q 'unpivot:.*measures.*non-empty' c55/stderr; then
  check_pass "c55 empty measures" "ok" "ok"
else
  FAIL "c55 wrong error: $(cat c55/stderr)"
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
