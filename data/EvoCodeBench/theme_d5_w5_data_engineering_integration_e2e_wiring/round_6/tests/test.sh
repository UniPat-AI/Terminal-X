#!/bin/bash
# Round 6 cumulative tests: regression + relaxed group + new pivot stage.

set -u

mkdir -p /logs/verifier
WORK="$(mktemp -d)"
cd "$WORK"

FAIL() { echo "FAIL: $1"; echo 0 > /logs/verifier/reward.txt; exit 0; }

# 1. binary present (or build now)
if [ ! -x /app/flowctl ]; then
  (cd /app && go build -o /app/flowctl ./cmd/flowctl) || FAIL "binary build"
fi
[ -x /app/flowctl ] || FAIL "binary present"

# Helper: run pipeline and capture stdout/stderr.
run_ok() {
  local dir="$1"
  /app/flowctl run --config "$dir/pipe.yaml" >"$dir/stdout" 2>"$dir/stderr"
  return $?
}

# --- Case 2: csv identity regression ---
mkdir -p c2
cat > c2/in.csv <<'CSV'
id,name
1,alpha
2,beta
CSV
cat > c2/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c2 || FAIL "case2 run"
EXPECTED='{"id":"1","name":"alpha"}
{"id":"2","name":"beta"}'
[ "$(cat c2/out.jsonl)" = "$EXPECTED" ] || FAIL "case2 output mismatch"

# --- Case 3: group with by present still works ---
mkdir -p c3
cat > c3/in.csv <<'CSV'
region,amount
NA,10
NA,20
EU,5
CSV
cat > c3/pipe.yaml <<'YAML'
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
run_ok c3 || FAIL "case3 run"
EXPECTED='{"region":"NA","total":"30"}
{"region":"EU","total":"5"}'
[ "$(cat c3/out.jsonl)" = "$EXPECTED" ] || FAIL "case3 group-with-by"

# --- Case 4: dedup first regression ---
mkdir -p c4
cat > c4/in.csv <<'CSV'
id,customer
1,alice
2,bob
3,alice
CSV
cat > c4/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c4 || FAIL "case4 run"
EXPECTED='{"id":"1","customer":"alice"}
{"id":"2","customer":"bob"}'
[ "$(cat c4/out.jsonl)" = "$EXPECTED" ] || FAIL "case4 dedup"

# --- Case 5: rank dense regression ---
mkdir -p c5
cat > c5/in.csv <<'CSV'
id,score
1,50
2,50
3,30
CSV
cat > c5/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: score
        as: number
        order: desc
        null_position: last
    method: dense
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c5 || FAIL "case5 run"
EXPECTED='{"id":"1","score":"50","r":"1"}
{"id":"2","score":"50","r":"1"}
{"id":"3","score":"30","r":"2"}'
[ "$(cat c5/out.jsonl)" = "$EXPECTED" ] || FAIL "case5 rank dense"

# --- Case 6: round-6 group relaxation: missing by column → empty-string bucket ---
mkdir -p c6
cat > c6/in.ndjson <<'JSON'
{"id":"1","region":"NA","amount":"10"}
{"id":"2","amount":"5"}
{"id":"3","region":"NA","amount":"20"}
{"id":"4","amount":"7"}
JSON
cat > c6/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: group
    by: [region]
    aggregates:
      - as: n
        op: count
      - as: total
        op: sum
        column: amount
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c6 || FAIL "case6 run"
EXPECTED='{"region":"NA","n":"2","total":"30"}
{"region":"","n":"2","total":"12"}'
[ "$(cat c6/out.jsonl)" = "$EXPECTED" ] || FAIL "case6 group relaxation: got $(cat c6/out.jsonl)"

# --- Case 7: group numeric-agg missing column → no contribution ---
mkdir -p c7
cat > c7/in.ndjson <<'JSON'
{"id":"1","region":"NA","amount":"10"}
{"id":"2","region":"NA"}
{"id":"3","region":"NA","amount":"20"}
{"id":"4","region":"EU"}
{"id":"5","region":"EU"}
JSON
cat > c7/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: group
    by: [region]
    aggregates:
      - as: n
        op: count
      - as: total
        op: sum
        column: amount
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c7 || FAIL "case7 run"
EXPECTED='{"region":"NA","n":"3","total":"30"}
{"region":"EU","n":"2","total":""}'
[ "$(cat c7/out.jsonl)" = "$EXPECTED" ] || FAIL "case7 missing numeric col: got $(cat c7/out.jsonl)"

# --- Case 8: group non-numeric abort ---
mkdir -p c8
cat > c8/in.csv <<'CSV'
region,amount
NA,10
NA,xyz
CSV
cat > c8/pipe.yaml <<'YAML'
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
/app/flowctl run --config c8/pipe.yaml >c8/stdout 2>c8/stderr
if [ $? -eq 0 ]; then FAIL "case8 should abort"; fi
grep -q 'group: non-numeric value in column amount at row 2' c8/stderr || FAIL "case8 error msg: got $(cat c8/stderr)"

# --- Case 9: pivot basic (README example) ---
mkdir -p c9
cat > c9/sales.csv <<'CSV'
region,customer,quarter,amount
NA,alice,Q1,100
NA,alice,Q2,200
NA,bob,Q1,50
EU,carol,Q1,75
EU,carol,Q2,25
NA,alice,Q3,
CSV
cat > c9/pipe.yaml <<'YAML'
input:
  path: sales.csv
  format: csv
stages:
  - type: pivot
    index: [region, customer]
    columns: quarter
    values: amount
    as: number
    agg: sum
    fill: "0"
    sort_columns: asc
    column_prefix: q_
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c9 || FAIL "case9 run: $(cat c9/stderr)"
EXPECTED='{"region":"NA","customer":"alice","q_Q1":"100","q_Q2":"200","q_Q3":"0"}
{"region":"NA","customer":"bob","q_Q1":"50","q_Q2":"0","q_Q3":"0"}
{"region":"EU","customer":"carol","q_Q1":"75","q_Q2":"25","q_Q3":"0"}'
[ "$(cat c9/out.jsonl)" = "$EXPECTED" ] || FAIL "case9 pivot basic: got $(cat c9/out.jsonl)"

# --- Case 10: pivot agg count under as: string ---
mkdir -p c10
cat > c10/in.csv <<'CSV'
region,quarter,label
NA,Q1,a
NA,Q1,b
EU,Q2,c
CSV
cat > c10/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: label
    as: string
    agg: count
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c10 || FAIL "case10 run: $(cat c10/stderr)"
EXPECTED='{"region":"NA","Q1":"2","Q2":""}
{"region":"EU","Q1":"","Q2":"1"}'
[ "$(cat c10/out.jsonl)" = "$EXPECTED" ] || FAIL "case10 pivot count: got $(cat c10/out.jsonl)"

# --- Case 11: pivot first with on_conflict: error → abort ---
mkdir -p c11
cat > c11/in.csv <<'CSV'
region,quarter,note
NA,Q1,first
NA,Q1,second
CSV
cat > c11/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: note
    as: string
    agg: first
    on_conflict: error
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c11/pipe.yaml >c11/stdout 2>c11/stderr
if [ $? -eq 0 ]; then FAIL "case11 should abort"; fi
grep -E -q 'pivot:.*duplicate.*NA.*Q1|pivot:.*cell.*NA.*Q1' c11/stderr || FAIL "case11 dup err: got $(cat c11/stderr)"

# --- Case 12: pivot first keep_first ---
mkdir -p c12
cp c11/in.csv c12/in.csv
cat > c12/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: note
    as: string
    agg: first
    on_conflict: keep_first
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c12 || FAIL "case12 run: $(cat c12/stderr)"
EXPECTED='{"region":"NA","Q1":"first"}'
[ "$(cat c12/out.jsonl)" = "$EXPECTED" ] || FAIL "case12: got $(cat c12/out.jsonl)"

# --- Case 13: pivot last keep_last ---
mkdir -p c13
cp c11/in.csv c13/in.csv
cat > c13/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: note
    as: string
    agg: last
    on_conflict: keep_last
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c13 || FAIL "case13 run: $(cat c13/stderr)"
EXPECTED='{"region":"NA","Q1":"second"}'
[ "$(cat c13/out.jsonl)" = "$EXPECTED" ] || FAIL "case13: got $(cat c13/out.jsonl)"

# --- Case 14: sort_columns desc ---
mkdir -p c14
cat > c14/in.csv <<'CSV'
region,quarter,amount
NA,Q1,10
NA,Q2,20
NA,Q3,30
CSV
cat > c14/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: amount
    as: number
    agg: sum
    sort_columns: desc
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c14 || FAIL "case14 run: $(cat c14/stderr)"
EXPECTED='{"region":"NA","Q3":"30","Q2":"20","Q1":"10"}'
[ "$(cat c14/out.jsonl)" = "$EXPECTED" ] || FAIL "case14 desc: got $(cat c14/out.jsonl)"

# --- Case 14b: sort_columns ingest ---
mkdir -p c14b
cat > c14b/in.csv <<'CSV'
region,quarter,amount
NA,Q3,30
NA,Q1,10
NA,Q2,20
CSV
cat > c14b/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: amount
    as: number
    agg: sum
    sort_columns: ingest
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c14b || FAIL "case14b run: $(cat c14b/stderr)"
EXPECTED='{"region":"NA","Q3":"30","Q1":"10","Q2":"20"}'
[ "$(cat c14b/out.jsonl)" = "$EXPECTED" ] || FAIL "case14b ingest: got $(cat c14b/out.jsonl)"

# --- Case 15: column_prefix ---
mkdir -p c15
cat > c15/in.csv <<'CSV'
region,quarter,amount
NA,Q1,10
CSV
cat > c15/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: amount
    as: number
    agg: sum
    column_prefix: pre_
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c15 || FAIL "case15 run"
EXPECTED='{"region":"NA","pre_Q1":"10"}'
[ "$(cat c15/out.jsonl)" = "$EXPECTED" ] || FAIL "case15: got $(cat c15/out.jsonl)"

# --- Case 16: strict_schema missing cell → abort ---
mkdir -p c16
cat > c16/in.csv <<'CSV'
region,quarter,amount
NA,Q1,10
NA,Q2,20
EU,Q1,5
CSV
cat > c16/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: amount
    as: number
    agg: sum
    strict_schema: true
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c16/pipe.yaml >c16/stdout 2>c16/stderr
if [ $? -eq 0 ]; then FAIL "case16 should abort"; fi
grep -E -q 'pivot:.*EU.*Q2|pivot:.*missing.*EU' c16/stderr || FAIL "case16 strict err: got $(cat c16/stderr)"

# --- Case 17: drop_empty sum with row having no contribution ---
mkdir -p c17
cat > c17/in.csv <<'CSV'
region,quarter,amount
NA,Q1,10
EU,Q1,
CSV
cat > c17/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: amount
    as: number
    agg: sum
    drop_empty: true
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c17 || FAIL "case17 run: $(cat c17/stderr)"
EXPECTED='{"region":"NA","Q1":"10"}'
[ "$(cat c17/out.jsonl)" = "$EXPECTED" ] || FAIL "case17 drop_empty: got $(cat c17/out.jsonl)"

# --- Case 18: as:number non-parseable → abort ---
mkdir -p c18
cat > c18/in.csv <<'CSV'
region,quarter,amount
NA,Q1,xyz
CSV
cat > c18/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: quarter
    values: amount
    as: number
    agg: sum
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c18/pipe.yaml >c18/stdout 2>c18/stderr
if [ $? -eq 0 ]; then FAIL "case18 should abort"; fi
grep -q 'pivot: non-numeric value in column amount at row 1' c18/stderr || FAIL "case18 err: got $(cat c18/stderr)"

# --- Case 19: agg:sum with as:string → config error ---
mkdir -p c19
cat > c19/in.csv <<'CSV'
a,b,c
1,2,3
CSV
cat > c19/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [a]
    columns: b
    values: c
    as: string
    agg: sum
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c19/pipe.yaml >c19/stdout 2>c19/stderr
if [ $? -eq 0 ]; then FAIL "case19 should abort"; fi
grep -E -q 'pivot:.*(sum.*as: number|sum.*requires.*number|as: string.*sum)' c19/stderr || FAIL "case19: got $(cat c19/stderr)"

# --- Case 20: agg:first with as:number → config error ---
mkdir -p c20
cp c19/in.csv c20/in.csv
cat > c20/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [a]
    columns: b
    values: c
    as: number
    agg: first
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c20/pipe.yaml >c20/stdout 2>c20/stderr
if [ $? -eq 0 ]; then FAIL "case20 should abort"; fi
grep -E -q 'pivot:.*(first.*as: string|first.*requires.*string|as: number.*first)' c20/stderr || FAIL "case20: got $(cat c20/stderr)"

# --- Case 21: on_conflict with agg:sum → config error ---
mkdir -p c21
cp c19/in.csv c21/in.csv
cat > c21/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [a]
    columns: b
    values: c
    as: number
    agg: sum
    on_conflict: keep_first
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c21/pipe.yaml >c21/stdout 2>c21/stderr
if [ $? -eq 0 ]; then FAIL "case21 should abort"; fi
grep -E -q 'pivot:.*on_conflict.*(first|last)' c21/stderr || FAIL "case21: got $(cat c21/stderr)"

# --- Case 22: unknown field ---
mkdir -p c22
cp c19/in.csv c22/in.csv
cat > c22/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [a]
    columns: b
    values: c
    as: number
    agg: sum
    bogus: 1
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c22/pipe.yaml >c22/stdout 2>c22/stderr
if [ $? -eq 0 ]; then FAIL "case22 should abort"; fi
grep -E -q 'pivot: unknown (field|key).*bogus' c22/stderr || FAIL "case22: got $(cat c22/stderr)"

# --- Case 23: missing required fields (index/columns/values/as/agg) ---
for miss in index columns values as agg; do
  d="c23_$miss"
  mkdir -p "$d"
  cp c19/in.csv "$d/in.csv"
  case "$miss" in
    index)   body='columns: b\nvalues: c\nas: number\nagg: sum' ;;
    columns) body='index: [a]\nvalues: c\nas: number\nagg: sum' ;;
    values)  body='index: [a]\ncolumns: b\nas: number\nagg: sum' ;;
    as)      body='index: [a]\ncolumns: b\nvalues: c\nagg: count' ;;
    agg)     body='index: [a]\ncolumns: b\nvalues: c\nas: number' ;;
  esac
  {
    echo "input:"
    echo "  path: in.csv"
    echo "  format: csv"
    echo "stages:"
    echo "  - type: pivot"
    printf '%b\n' "$body" | sed 's/^/    /'
    echo "output:"
    echo "  path: out.jsonl"
    echo "  format: jsonl"
  } > "$d/pipe.yaml"
  /app/flowctl run --config "$d/pipe.yaml" >"$d/stdout" 2>"$d/stderr"
  if [ $? -eq 0 ]; then FAIL "case23 missing $miss should abort"; fi
  grep -q "pivot:" "$d/stderr" || FAIL "case23 $miss pivot err prefix: got $(cat $d/stderr)"
done

# --- Case 24: keep_last with agg: first → config error ---
mkdir -p c24
cp c19/in.csv c24/in.csv
cat > c24/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [a]
    columns: b
    values: c
    as: string
    agg: first
    on_conflict: keep_last
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config c24/pipe.yaml >c24/stdout 2>c24/stderr
if [ $? -eq 0 ]; then FAIL "case24 should abort"; fi
grep -E -q 'pivot:.*keep_last.*first|pivot:.*first.*keep_last' c24/stderr || FAIL "case24: got $(cat c24/stderr)"

# --- Case 25: rank → pivot (compose) uses rank's into as values ---
mkdir -p c25
cat > c25/in.csv <<'CSV'
region,q,score
NA,Q1,10
NA,Q1,20
NA,Q2,5
CSV
cat > c25/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: score
        as: number
        order: asc
        null_position: last
    method: row
    into: rnk
  - type: pivot
    index: [region]
    columns: q
    values: rnk
    as: number
    agg: max
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c25 || FAIL "case25 run: $(cat c25/stderr)"
# Sorted ascending: Q2(5)->rnk 1, Q1(10)->rnk 2, Q1(20)->rnk 3. Pivot max per region/q:
# NA/Q1: max(2,3)=3 ; NA/Q2: 1
EXPECTED='{"region":"NA","Q1":"3","Q2":"1"}'
[ "$(cat c25/out.jsonl)" = "$EXPECTED" ] || FAIL "case25: got $(cat c25/out.jsonl)"

# --- Case 26: pivot → group compose ---
mkdir -p c26
cat > c26/in.csv <<'CSV'
region,q,amount
NA,Q1,10
NA,Q2,20
EU,Q1,5
CSV
cat > c26/pipe.yaml <<'YAML'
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
  - type: group
    by: [region]
    aggregates:
      - as: n
        op: count
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c26 || FAIL "case26 run: $(cat c26/stderr)"
EXPECTED='{"region":"NA","n":"1"}
{"region":"EU","n":"1"}'
[ "$(cat c26/out.jsonl)" = "$EXPECTED" ] || FAIL "case26 compose: got $(cat c26/out.jsonl)"

# --- Case 27: NDJSON input with pivot ---
mkdir -p c27
cat > c27/in.ndjson <<'JSON'
{"region":"NA","q":"Q1","amount":"10"}
{"region":"NA","q":"Q2","amount":"20"}
{"region":"EU","q":"Q1","amount":"5"}
JSON
cat > c27/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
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
run_ok c27 || FAIL "case27 run: $(cat c27/stderr)"
EXPECTED='{"region":"NA","Q1":"10","Q2":"20"}
{"region":"EU","Q1":"5","Q2":"0"}'
[ "$(cat c27/out.jsonl)" = "$EXPECTED" ] || FAIL "case27 ndjson: got $(cat c27/out.jsonl)"

# --- Case 28: missing index column on record → treated as "" ---
mkdir -p c28
cat > c28/in.ndjson <<'JSON'
{"region":"NA","q":"Q1","amount":"10"}
{"q":"Q1","amount":"5"}
JSON
cat > c28/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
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
run_ok c28 || FAIL "case28 run: $(cat c28/stderr)"
EXPECTED='{"region":"NA","Q1":"10"}
{"region":"","Q1":"5"}'
[ "$(cat c28/out.jsonl)" = "$EXPECTED" ] || FAIL "case28 missing idx: got $(cat c28/out.jsonl)"

# --- Case 29: empty-string pivot value creates prefixed column ---
mkdir -p c29
cat > c29/in.ndjson <<'JSON'
{"region":"NA","q":"","amount":"7"}
JSON
cat > c29/pipe.yaml <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: pivot
    index: [region]
    columns: q
    values: amount
    as: number
    agg: sum
    column_prefix: Z_
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c29 || FAIL "case29 run: $(cat c29/stderr)"
EXPECTED='{"region":"NA","Z_":"7"}'
[ "$(cat c29/out.jsonl)" = "$EXPECTED" ] || FAIL "case29 empty col: got $(cat c29/out.jsonl)"

# --- Case 30: empty pivot input (zero records) ---
mkdir -p c30
cat > c30/in.csv <<'CSV'
region,q,amount
CSV
cat > c30/pipe.yaml <<'YAML'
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
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c30 || FAIL "case30 run: $(cat c30/stderr)"
# Output should be empty.
[ ! -s c30/out.jsonl ] || FAIL "case30 expected empty output, got $(cat c30/out.jsonl)"

# --- Case 31: pivot avg ---
mkdir -p c31
cat > c31/in.csv <<'CSV'
region,q,amount
NA,Q1,10
NA,Q1,30
NA,Q2,20
CSV
cat > c31/pipe.yaml <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: pivot
    index: [region]
    columns: q
    values: amount
    as: number
    agg: avg
    fill: "-"
output:
  path: out.jsonl
  format: jsonl
YAML
run_ok c31 || FAIL "case31 run"
EXPECTED='{"region":"NA","Q1":"20","Q2":"20"}'
[ "$(cat c31/out.jsonl)" = "$EXPECTED" ] || FAIL "case31 avg: got $(cat c31/out.jsonl)"

echo PASS
echo 1 > /logs/verifier/reward.txt
exit 0
