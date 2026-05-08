#!/bin/bash
# Round 1 cumulative test. Verifies the flowctl binary wires input -> stages
# -> output end-to-end with the full hardened feature set:
#   - CSV and NDJSON inputs (order-preserving, string-only values)
#   - Stages: filter (string ==/!=, numeric <,<=,>,>=, non-numeric drop,
#     missing column drop, --strict), project (rename, reorder, missing
#     column -> ""), sort (multi-key asc/desc, as string|number, stable),
#     limit (count >=0, count=0, count > len)
#   - Output: jsonl to file (atomic all-or-nothing) or stdout via path: "-"
#   - Optional output.columns explicit schema (drop extras, fill missing)
#   - Extended summary line with dropped_nonnumeric / dropped_missing
#   - JSON escaping rules (\\, \", control-codes, non-ASCII verbatim)
#
# Design notes:
#   * No set -e: run every case, then compute reward once at the end.
#   * Each case increments TOTAL; PASSED increments only when assertions hold.
#   * reward.txt is written exactly once at the end.

TOTAL=0
PASSED=0
FAILED_CASES=""

mkdir -p /logs/verifier
WORK="$(mktemp -d)"

pass() {
  PASSED=$((PASSED + 1))
  echo "PASS: $1"
}

fail() {
  FAILED_CASES="${FAILED_CASES}\n  - $1: $2"
  echo "FAIL: $1: $2"
}

case_start() {
  TOTAL=$((TOTAL + 1))
  echo ""
  echo "=== Case $TOTAL: $1 ==="
}

# Summary regex: all four counters, in order.
SUMMARY_RE='^flowctl: processed=[0-9]+ emitted=[0-9]+ dropped_nonnumeric=[0-9]+ dropped_missing=[0-9]+$'

# ---- Sanity: binary exists or buildable ----
case_start "binary present or buildable"
if [ ! -x /app/flowctl ]; then
  (cd /app && go build -o /app/flowctl ./cmd/flowctl) >"$WORK/build.log" 2>&1
fi
if [ -x /app/flowctl ]; then
  pass "flowctl binary exists"
else
  fail "flowctl binary exists" "not built; see $WORK/build.log"
fi

# ---- Case: empty stages, identity passthrough, new summary format ----
case_start "identity passthrough (csv) with full summary"
mkdir -p "$WORK/a"
cat > "$WORK/a/in.csv" <<'CSV'
id,name,amount
1,alpha,10
2,beta,20
3,gamma,30
CSV
cat > "$WORK/a/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/a/pipe.yaml" 2>"$WORK/a/stderr"
EC=$?
EXP='{"id":"1","name":"alpha","amount":"10"}
{"id":"2","name":"beta","amount":"20"}
{"id":"3","name":"gamma","amount":"30"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/a/out.jsonl)" = "$EXP" ] \
  && grep -qE "$SUMMARY_RE" "$WORK/a/stderr" \
  && grep -q '^flowctl: processed=3 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/a/stderr"; then
  pass "identity passthrough"
else
  fail "identity passthrough" "exit=$EC stderr=$(cat $WORK/a/stderr 2>&1) out=$(cat $WORK/a/out.jsonl 2>/dev/null)"
fi

# ---- Case: summary must be last line on stderr ----
case_start "summary is last stderr line"
tail -1 "$WORK/a/stderr" | grep -qE "$SUMMARY_RE"
if [ $? = 0 ]; then
  pass "summary last line"
else
  fail "summary last line" "last line: $(tail -1 $WORK/a/stderr)"
fi

# ---- Case: filter string == ----
case_start "filter string equality"
mkdir -p "$WORK/b"
cat > "$WORK/b/in.csv" <<'CSV'
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
CSV
cat > "$WORK/b/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: paid
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/b/pipe.yaml" 2>"$WORK/b/stderr"
EC=$?
EXPECTED_B='{"order_id":"1001","customer":"alice","amount":"42.50","currency":"USD","status":"paid"}
{"order_id":"1003","customer":"carol","amount":"120.00","currency":"EUR","status":"paid"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/b/out.jsonl)" = "$EXPECTED_B" ] \
  && grep -q '^flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/b/stderr"; then
  pass "filter string equality"
else
  fail "filter string equality" "exit=$EC got=$(cat $WORK/b/out.jsonl 2>/dev/null) stderr=$(cat $WORK/b/stderr)"
fi

# ---- Case: filter string != ----
case_start "filter string inequality"
mkdir -p "$WORK/c"
cat > "$WORK/c/in.csv" <<'CSV'
id,tier
1,gold
2,silver
3,gold
4,bronze
CSV
cat > "$WORK/c/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: tier
      op: "!="
      value: gold
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/c/pipe.yaml" 2>"$WORK/c/stderr"
EC=$?
EXP_C='{"id":"2","tier":"silver"}
{"id":"4","tier":"bronze"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/c/out.jsonl)" = "$EXP_C" ]; then
  pass "filter string inequality"
else
  fail "filter string inequality" "exit=$EC got=$(cat $WORK/c/out.jsonl 2>/dev/null)"
fi

# ---- Case: numeric filter > ----
case_start "numeric filter >"
mkdir -p "$WORK/d"
cat > "$WORK/d/in.csv" <<'CSV'
id,amount
1,10
2,25
3,100
4,7.5
CSV
cat > "$WORK/d/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: amount
      op: ">"
      value: 20
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d/pipe.yaml" 2>"$WORK/d/stderr"
EC=$?
EXP_D='{"id":"2","amount":"25"}
{"id":"3","amount":"100"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d/out.jsonl)" = "$EXP_D" ]; then
  pass "numeric filter >"
else
  fail "numeric filter >" "exit=$EC got=$(cat $WORK/d/out.jsonl 2>/dev/null)"
fi

# ---- Case: numeric filter drops non-numeric row, increments D1 ----
case_start "numeric filter drops non-numeric row"
mkdir -p "$WORK/e"
cat > "$WORK/e/in.csv" <<'CSV'
id,amount
1,10
2,NA
3,50
CSV
cat > "$WORK/e/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/e/pipe.yaml" 2>"$WORK/e/stderr"
EC=$?
EXP_E='{"id":"1","amount":"10"}
{"id":"3","amount":"50"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/e/out.jsonl)" = "$EXP_E" ] \
  && grep -q '^flowctl: filter: drop non-numeric row 2$' "$WORK/e/stderr" \
  && grep -q '^flowctl: processed=3 emitted=2 dropped_nonnumeric=1 dropped_missing=0$' "$WORK/e/stderr"; then
  pass "numeric filter drops non-numeric row"
else
  fail "numeric filter drops non-numeric row" "exit=$EC got=$(cat $WORK/e/out.jsonl 2>/dev/null) stderr=$(cat $WORK/e/stderr)"
fi

# ---- Case: filter missing column drop ----
case_start "filter missing column drop"
mkdir -p "$WORK/mc"
cat > "$WORK/mc/in.csv" <<'CSV'
id,amount
1,10
2,20
CSV
cat > "$WORK/mc/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: missing
      op: "=="
      value: x
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/mc/pipe.yaml" 2>"$WORK/mc/stderr"
EC=$?
if [ "$EC" = "0" ] \
  && [ ! -s "$WORK/mc/out.jsonl" ] \
  && grep -q '^flowctl: filter: missing column missing$' "$WORK/mc/stderr" \
  && grep -q '^flowctl: processed=2 emitted=0 dropped_nonnumeric=0 dropped_missing=2$' "$WORK/mc/stderr"; then
  pass "filter missing column drop"
else
  fail "filter missing column drop" "exit=$EC out=$(cat $WORK/mc/out.jsonl 2>/dev/null) stderr=$(cat $WORK/mc/stderr)"
fi

# ---- Case: --strict aborts on non-numeric row ----
case_start "--strict aborts on non-numeric"
mkdir -p "$WORK/s1"
cat > "$WORK/s1/in.csv" <<'CSV'
id,amount
1,10
2,NA
3,50
CSV
cat > "$WORK/s1/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/s1/pipe.yaml" --strict 2>"$WORK/s1/stderr"
EC=$?
if [ "$EC" != "0" ] \
  && ! grep -qE "$SUMMARY_RE" "$WORK/s1/stderr"; then
  pass "--strict aborts on non-numeric"
else
  fail "--strict aborts on non-numeric" "exit=$EC stderr=$(cat $WORK/s1/stderr)"
fi

# ---- Case: --strict aborts on missing column ----
case_start "--strict aborts on missing column"
mkdir -p "$WORK/s2"
cat > "$WORK/s2/in.csv" <<'CSV'
id,amount
1,10
CSV
cat > "$WORK/s2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: does_not_exist
      op: "=="
      value: x
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/s2/pipe.yaml" --strict 2>"$WORK/s2/stderr"
EC=$?
if [ "$EC" != "0" ] \
  && ! grep -qE "$SUMMARY_RE" "$WORK/s2/stderr"; then
  pass "--strict aborts on missing column"
else
  fail "--strict aborts on missing column" "exit=$EC stderr=$(cat $WORK/s2/stderr)"
fi

# ---- Case: project rename + reorder ----
case_start "project rename and reorder"
mkdir -p "$WORK/f"
cat > "$WORK/f/in.csv" <<'CSV'
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
CSV
cat > "$WORK/f/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: project
    columns:
      - order_id
      - name: customer
        as: buyer
      - amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/f/pipe.yaml" 2>"$WORK/f/stderr"
EC=$?
EXP_F='{"order_id":"1001","buyer":"alice","amount":"42.50"}
{"order_id":"1002","buyer":"bob","amount":"17.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/f/out.jsonl)" = "$EXP_F" ]; then
  pass "project rename and reorder"
else
  fail "project rename and reorder" "exit=$EC got=$(cat $WORK/f/out.jsonl 2>/dev/null)"
fi

# ---- Case: project missing column -> empty ----
case_start "project missing column -> empty"
mkdir -p "$WORK/g"
cat > "$WORK/g/in.csv" <<'CSV'
id,tier
1,gold
2,silver
CSV
cat > "$WORK/g/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: project
    columns:
      - id
      - nonexistent
      - tier
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/g/pipe.yaml" 2>"$WORK/g/stderr"
EC=$?
EXP_G='{"id":"1","nonexistent":"","tier":"gold"}
{"id":"2","nonexistent":"","tier":"silver"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/g/out.jsonl)" = "$EXP_G" ]; then
  pass "project missing column -> empty"
else
  fail "project missing column -> empty" "exit=$EC got=$(cat $WORK/g/out.jsonl 2>/dev/null)"
fi

# ---- Case: filter + project composition ----
case_start "filter + project composition"
mkdir -p "$WORK/h"
cat > "$WORK/h/in.csv" <<'CSV'
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
1004,dave,5.00,USD,paid
CSV
cat > "$WORK/h/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: paid
  - type: project
    columns:
      - order_id
      - name: customer
        as: buyer
      - amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/h/pipe.yaml" 2>"$WORK/h/stderr"
EC=$?
EXP_H='{"order_id":"1001","buyer":"alice","amount":"42.50"}
{"order_id":"1003","buyer":"carol","amount":"120.00"}
{"order_id":"1004","buyer":"dave","amount":"5.00"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/h/out.jsonl)" = "$EXP_H" ] \
  && grep -q '^flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/h/stderr"; then
  pass "filter + project composition"
else
  fail "filter + project composition" "exit=$EC got=$(cat $WORK/h/out.jsonl 2>/dev/null) stderr=$(cat $WORK/h/stderr)"
fi

# ---- Case: sort by single numeric key, descending ----
case_start "sort numeric desc"
mkdir -p "$WORK/so1"
cat > "$WORK/so1/in.csv" <<'CSV'
id,amount
1,42.50
2,120.00
3,5.00
4,17.00
CSV
cat > "$WORK/so1/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: sort
    keys:
      - column: amount
        order: desc
        as: number
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/so1/pipe.yaml" 2>"$WORK/so1/stderr"
EC=$?
EXP_SO1='{"id":"2","amount":"120.00"}
{"id":"1","amount":"42.50"}
{"id":"4","amount":"17.00"}
{"id":"3","amount":"5.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/so1/out.jsonl)" = "$EXP_SO1" ]; then
  pass "sort numeric desc"
else
  fail "sort numeric desc" "exit=$EC got=$(cat $WORK/so1/out.jsonl 2>/dev/null)"
fi

# ---- Case: sort multi-key (asc string then desc number) with stable tie-break ----
case_start "sort multi-key stable"
mkdir -p "$WORK/so2"
cat > "$WORK/so2/in.csv" <<'CSV'
id,group,amount
1,A,10
2,B,30
3,A,20
4,B,30
5,A,20
CSV
cat > "$WORK/so2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: sort
    keys:
      - column: group
        order: asc
      - column: amount
        order: desc
        as: number
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/so2/pipe.yaml" 2>"$WORK/so2/stderr"
EC=$?
# group A: amount desc => 20,20,10 -> ids 3,5,1 (3 before 5: stable)
# group B: amount desc => 30,30    -> ids 2,4 (stable)
EXP_SO2='{"id":"3","group":"A","amount":"20"}
{"id":"5","group":"A","amount":"20"}
{"id":"1","group":"A","amount":"10"}
{"id":"2","group":"B","amount":"30"}
{"id":"4","group":"B","amount":"30"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/so2/out.jsonl)" = "$EXP_SO2" ]; then
  pass "sort multi-key stable"
else
  fail "sort multi-key stable" "exit=$EC got=$(cat $WORK/so2/out.jsonl 2>/dev/null)"
fi

# ---- Case: sort as:number fails on non-numeric ----
case_start "sort as:number aborts on non-numeric"
mkdir -p "$WORK/so3"
cat > "$WORK/so3/in.csv" <<'CSV'
id,amount
1,10
2,NA
CSV
cat > "$WORK/so3/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: sort
    keys:
      - column: amount
        as: number
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/so3/pipe.yaml" 2>"$WORK/so3/stderr"
EC=$?
if [ "$EC" != "0" ]; then
  pass "sort as:number aborts on non-numeric"
else
  fail "sort as:number aborts on non-numeric" "exit=$EC stderr=$(cat $WORK/so3/stderr)"
fi

# ---- Case: limit count=2 ----
case_start "limit count=2"
mkdir -p "$WORK/lm"
cat > "$WORK/lm/in.csv" <<'CSV'
id
1
2
3
4
5
CSV
cat > "$WORK/lm/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: limit
    count: 2
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/lm/pipe.yaml" 2>"$WORK/lm/stderr"
EC=$?
EXP_LM='{"id":"1"}
{"id":"2"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/lm/out.jsonl)" = "$EXP_LM" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/lm/stderr"; then
  pass "limit count=2"
else
  fail "limit count=2" "exit=$EC got=$(cat $WORK/lm/out.jsonl 2>/dev/null) stderr=$(cat $WORK/lm/stderr)"
fi

# ---- Case: limit count=0 yields empty output ----
case_start "limit count=0"
mkdir -p "$WORK/lm0"
cat > "$WORK/lm0/in.csv" <<'CSV'
id
1
2
CSV
cat > "$WORK/lm0/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: limit
    count: 0
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/lm0/pipe.yaml" 2>"$WORK/lm0/stderr"
EC=$?
if [ "$EC" = "0" ] \
  && [ ! -s "$WORK/lm0/out.jsonl" ] \
  && grep -q '^flowctl: processed=2 emitted=0 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/lm0/stderr"; then
  pass "limit count=0"
else
  fail "limit count=0" "exit=$EC out_size=$(wc -c < $WORK/lm0/out.jsonl 2>/dev/null) stderr=$(cat $WORK/lm0/stderr)"
fi

# ---- Case: limit count > len passes everything ----
case_start "limit count > len"
mkdir -p "$WORK/lmb"
cat > "$WORK/lmb/in.csv" <<'CSV'
id
1
2
CSV
cat > "$WORK/lmb/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: limit
    count: 999
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/lmb/pipe.yaml" 2>"$WORK/lmb/stderr"
EC=$?
EXP_LMB='{"id":"1"}
{"id":"2"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/lmb/out.jsonl)" = "$EXP_LMB" ]; then
  pass "limit count > len"
else
  fail "limit count > len" "exit=$EC got=$(cat $WORK/lmb/out.jsonl 2>/dev/null)"
fi

# ---- Case: NDJSON input, order preserved, union header ----
case_start "ndjson input"
mkdir -p "$WORK/nd"
cat > "$WORK/nd/in.ndjson" <<'NDJSON'
{"id":"1","name":"alpha"}

{"id":"2","name":"beta"}
{"id":"3","name":"gamma"}
NDJSON
cat > "$WORK/nd/pipe.yaml" <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/nd/pipe.yaml" 2>"$WORK/nd/stderr"
EC=$?
EXP_ND='{"id":"1","name":"alpha"}
{"id":"2","name":"beta"}
{"id":"3","name":"gamma"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/nd/out.jsonl)" = "$EXP_ND" ] \
  && grep -q '^flowctl: processed=3 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/nd/stderr"; then
  pass "ndjson input"
else
  fail "ndjson input" "exit=$EC got=$(cat $WORK/nd/out.jsonl 2>/dev/null) stderr=$(cat $WORK/nd/stderr)"
fi

# ---- Case: NDJSON with non-string value must abort ----
case_start "ndjson rejects non-string value"
mkdir -p "$WORK/ndj"
cat > "$WORK/ndj/in.ndjson" <<'NDJSON'
{"id":"1","amount":10}
NDJSON
cat > "$WORK/ndj/pipe.yaml" <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/ndj/pipe.yaml" 2>"$WORK/ndj/stderr"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: ' "$WORK/ndj/stderr"; then
  pass "ndjson rejects non-string value"
else
  fail "ndjson rejects non-string value" "exit=$EC stderr=$(cat $WORK/ndj/stderr)"
fi

# ---- Case: output.columns explicit schema drops extras and fills missing ----
case_start "output.columns explicit schema"
mkdir -p "$WORK/oc"
cat > "$WORK/oc/in.csv" <<'CSV'
id,name,amount,extra
1,alpha,10,x
2,beta,20,y
CSV
cat > "$WORK/oc/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
  columns: [id, amount, missing]
YAML
/app/flowctl run --config "$WORK/oc/pipe.yaml" 2>"$WORK/oc/stderr"
EC=$?
EXP_OC='{"id":"1","amount":"10","missing":""}
{"id":"2","amount":"20","missing":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/oc/out.jsonl)" = "$EXP_OC" ]; then
  pass "output.columns explicit schema"
else
  fail "output.columns explicit schema" "exit=$EC got=$(cat $WORK/oc/out.jsonl 2>/dev/null)"
fi

# ---- Case: output path '-' writes to stdout, summary on stderr ----
case_start "output path dash -> stdout"
mkdir -p "$WORK/sd"
cat > "$WORK/sd/in.csv" <<'CSV'
id,name
1,alpha
2,beta
CSV
cat > "$WORK/sd/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: "-"
  format: jsonl
YAML
/app/flowctl run --config "$WORK/sd/pipe.yaml" >"$WORK/sd/out" 2>"$WORK/sd/err"
EC=$?
EXP_SD='{"id":"1","name":"alpha"}
{"id":"2","name":"beta"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/sd/out)" = "$EXP_SD" ] \
  && grep -qE "$SUMMARY_RE" "$WORK/sd/err"; then
  pass "output path dash -> stdout"
else
  fail "output path dash -> stdout" "exit=$EC out=$(cat $WORK/sd/out) err=$(cat $WORK/sd/err)"
fi

# ---- Case: JSON escaping validity (quote, newline, control) ----
case_start "JSON escaping"
mkdir -p "$WORK/i"
printf 'id,note\n' > "$WORK/i/in.csv"
printf '1,"a""b"\n' >> "$WORK/i/in.csv"
printf '2,"line1\nline2"\n' >> "$WORK/i/in.csv"
cat > "$WORK/i/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/i/pipe.yaml" 2>"$WORK/i/stderr"
EC=$?
if [ "$EC" = "0" ] && [ -f "$WORK/i/out.jsonl" ]; then
  LINES=$(wc -l < "$WORK/i/out.jsonl")
  PROCESSED=$(grep -oE 'processed=[0-9]+' "$WORK/i/stderr" | head -1 | cut -d= -f2)
  if [ "$LINES" -eq 2 ] && [ "$PROCESSED" -eq 2 ]; then
    VALID=1
    while IFS= read -r line; do
      echo "$line" | python3 -c 'import sys,json; json.loads(sys.stdin.read())' 2>/dev/null || VALID=0
    done < "$WORK/i/out.jsonl"
    if [ "$VALID" = "1" ]; then
      pass "JSON escaping (lines valid)"
    else
      fail "JSON escaping (lines valid)" "not all lines are valid JSON: $(cat $WORK/i/out.jsonl)"
    fi
  else
    fail "JSON escaping (line count)" "lines=$LINES processed=$PROCESSED"
  fi
else
  fail "JSON escaping (exit/file)" "exit=$EC stderr=$(cat $WORK/i/stderr 2>/dev/null)"
fi

# ---- Case: non-ASCII emitted verbatim (no \u escapes) ----
case_start "non-ascii verbatim"
mkdir -p "$WORK/ua"
printf 'id,name\n1,"ünîcode"\n' > "$WORK/ua/in.csv"
cat > "$WORK/ua/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/ua/pipe.yaml" 2>"$WORK/ua/stderr"
EC=$?
# Must contain the literal UTF-8 bytes, not a \u escape.
if [ "$EC" = "0" ] \
  && grep -q 'ünîcode' "$WORK/ua/out.jsonl" \
  && ! grep -q '\\u00' "$WORK/ua/out.jsonl"; then
  pass "non-ascii verbatim"
else
  fail "non-ascii verbatim" "exit=$EC got=$(cat $WORK/ua/out.jsonl 2>/dev/null)"
fi

# ---- Case: missing required flag ----
case_start "missing --config"
/app/flowctl run 2>"$WORK/j.err" >/dev/null
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: ' "$WORK/j.err"; then
  pass "missing --config"
else
  fail "missing --config" "exit=$EC stderr=$(cat $WORK/j.err)"
fi

# ---- Case: unknown subcommand ----
case_start "unknown subcommand"
/app/flowctl bogus 2>"$WORK/sub.err" >/dev/null
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: ' "$WORK/sub.err"; then
  pass "unknown subcommand"
else
  fail "unknown subcommand" "exit=$EC stderr=$(cat $WORK/sub.err)"
fi

# ---- Case: unsupported input format ----
case_start "unsupported input format"
mkdir -p "$WORK/k"
cat > "$WORK/k/pipe.yaml" <<'YAML'
input:
  path: nope.csv
  format: parquet
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k/pipe.yaml" 2>"$WORK/k/stderr"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: config:' "$WORK/k/stderr"; then
  pass "unsupported input format"
else
  fail "unsupported input format" "exit=$EC stderr=$(cat $WORK/k/stderr)"
fi

# ---- Case: missing top-level section (no output) ----
case_start "missing output section"
mkdir -p "$WORK/mo"
cat > "$WORK/mo/pipe.yaml" <<'YAML'
input:
  path: whatever.csv
  format: csv
stages: []
YAML
/app/flowctl run --config "$WORK/mo/pipe.yaml" 2>"$WORK/mo/stderr"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: config:' "$WORK/mo/stderr"; then
  pass "missing output section"
else
  fail "missing output section" "exit=$EC stderr=$(cat $WORK/mo/stderr)"
fi

# ---- Case: bad row aborts run, no partial file left ----
case_start "bad row aborts run"
mkdir -p "$WORK/l"
cat > "$WORK/l/in.csv" <<'CSV'
id,name
1,alpha
2,beta,extra
CSV
cat > "$WORK/l/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
echo 'STALE' > "$WORK/l/out.jsonl"
/app/flowctl run --config "$WORK/l/pipe.yaml" 2>"$WORK/l/stderr"
EC=$?
if [ "$EC" != "0" ]; then
  if [ ! -f "$WORK/l/out.jsonl" ] || grep -q '^STALE$' "$WORK/l/out.jsonl"; then
    pass "bad row aborts run"
  else
    fail "bad row aborts run" "partial output present: $(cat $WORK/l/out.jsonl)"
  fi
else
  fail "bad row aborts run" "expected failure but exit=0"
fi

# ---- Case: deterministic output order (unchanged between runs, input order kept) ----
case_start "deterministic output order"
mkdir -p "$WORK/m"
cat > "$WORK/m/in.csv" <<'CSV'
seq,name
5,e
1,a
3,c
2,b
4,d
CSV
cat > "$WORK/m/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/m/pipe.yaml" 2>/dev/null
cp "$WORK/m/out.jsonl" "$WORK/m/out1.jsonl"
/app/flowctl run --config "$WORK/m/pipe.yaml" 2>/dev/null
if diff -q "$WORK/m/out1.jsonl" "$WORK/m/out.jsonl" >/dev/null; then
  FIRST=$(head -1 "$WORK/m/out.jsonl")
  LAST=$(tail -1 "$WORK/m/out.jsonl")
  if echo "$FIRST" | grep -q '"seq":"5"' && echo "$LAST" | grep -q '"seq":"4"'; then
    pass "deterministic output order"
  else
    fail "deterministic output order" "order: first=$FIRST last=$LAST"
  fi
else
  fail "deterministic output order" "two runs differ"
fi

# ---- Case: full pipeline sample from instruction ----
case_start "full sample pipeline (filter+sort+project)"
mkdir -p "$WORK/fp"
cat > "$WORK/fp/orders.csv" <<'CSV'
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
CSV
cat > "$WORK/fp/pipe.yaml" <<'YAML'
input:
  path: orders.csv
  format: csv
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: paid
  - type: sort
    keys:
      - column: amount
        order: desc
        as: number
  - type: project
    columns:
      - order_id
      - name: customer
        as: buyer
      - amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/fp/pipe.yaml" 2>"$WORK/fp/stderr"
EC=$?
EXP_FP='{"order_id":"1003","buyer":"carol","amount":"120.00"}
{"order_id":"1001","buyer":"alice","amount":"42.50"}'
if [ "$EC" = "0" ] \
  && [ "$(cat $WORK/fp/out.jsonl)" = "$EXP_FP" ] \
  && grep -q '^flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/fp/stderr"; then
  pass "full sample pipeline"
else
  fail "full sample pipeline" "exit=$EC got=$(cat $WORK/fp/out.jsonl 2>/dev/null) stderr=$(cat $WORK/fp/stderr)"
fi

# --- final reward ---
echo ""
echo "=============================="
echo "Round 1: $PASSED / $TOTAL cases passed"
if [ -n "$FAILED_CASES" ]; then
  echo -e "Failed cases:$FAILED_CASES"
fi

if [ "$PASSED" = "$TOTAL" ]; then
  REWARD=1
else
  REWARD=0
fi
echo "$REWARD" > /logs/verifier/reward.txt
exit 0
