#!/bin/bash
# Round 5 cumulative test: regression coverage for rounds 1-4 plus the
# new `rank` stage.

TOTAL=0
PASSED=0
FAILED_CASES=""

mkdir -p /logs/verifier
WORK="$(mktemp -d)"

pass() { PASSED=$((PASSED + 1)); echo "PASS: $1"; }
fail() { FAILED_CASES="${FAILED_CASES}\n  - $1: $2"; echo "FAIL: $1: $2"; }
case_start() { TOTAL=$((TOTAL + 1)); echo ""; echo "=== Case $TOTAL: $1 ==="; }

SUMMARY_RE='^flowctl: processed=[0-9]+ emitted=[0-9]+ dropped_nonnumeric=[0-9]+ dropped_missing=[0-9]+$'

# ---- binary present ----
case_start "binary present or buildable"
if [ ! -x /app/flowctl ]; then
  (cd /app && go build -o /app/flowctl ./cmd/flowctl) >"$WORK/build.log" 2>&1
fi
if [ -x /app/flowctl ]; then pass "flowctl binary"; else fail "flowctl binary" "not built"; fi

# ---- regression: rounds 1-4 cumulative ----
case_start "regression: csv identity"
mkdir -p "$WORK/r1"
cat > "$WORK/r1/in.csv" <<'CSV'
id,name
1,alpha
2,beta
CSV
cat > "$WORK/r1/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/r1/pipe.yaml" 2>"$WORK/r1/err"
EXPECTED='{"id":"1","name":"alpha"}
{"id":"2","name":"beta"}'
if [ "$(cat "$WORK/r1/out.jsonl")" = "$EXPECTED" ]; then pass "csv identity"; else fail "csv identity" "$(cat $WORK/r1/out.jsonl)"; fi

case_start "regression: sort missing numeric key sentinel (round-4 correction)"
mkdir -p "$WORK/r2"
cat > "$WORK/r2/in.csv" <<'CSV'
id,score
1,10
2,
3,7
4,20
CSV
cat > "$WORK/r2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: sort
    keys:
      - column: score
        as: number
        order: asc
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/r2/pipe.yaml" 2>"$WORK/r2/err"
EXPECTED='{"id":"2","score":""}
{"id":"3","score":"7"}
{"id":"1","score":"10"}
{"id":"4","score":"20"}'
if [ "$(cat "$WORK/r2/out.jsonl")" = "$EXPECTED" ]; then pass "sort sentinel correction"; else fail "sort sentinel correction" "$(cat $WORK/r2/out.jsonl)"; fi

case_start "regression: dedup first"
mkdir -p "$WORK/r3"
cat > "$WORK/r3/in.csv" <<'CSV'
id,customer
1,alice
2,bob
3,alice
CSV
cat > "$WORK/r3/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/r3/pipe.yaml" 2>"$WORK/r3/err"
EXPECTED='{"id":"1","customer":"alice"}
{"id":"2","customer":"bob"}'
if [ "$(cat "$WORK/r3/out.jsonl")" = "$EXPECTED" ]; then pass "dedup first regression"; else fail "dedup first regression" "$(cat $WORK/r3/out.jsonl)"; fi

case_start "regression: dedup keep unique"
mkdir -p "$WORK/r4"
cat > "$WORK/r4/in.csv" <<'CSV'
id,customer
1,alice
2,bob
3,alice
4,carol
CSV
cat > "$WORK/r4/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: unique
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/r4/pipe.yaml" 2>"$WORK/r4/err"
EXPECTED='{"id":"2","customer":"bob"}
{"id":"4","customer":"carol"}'
if [ "$(cat "$WORK/r4/out.jsonl")" = "$EXPECTED" ]; then pass "dedup unique regression"; else fail "dedup unique regression" "$(cat $WORK/r4/out.jsonl)"; fi

# ---- rank: dense basic (from instruction example) ----
case_start "rank: dense basic"
mkdir -p "$WORK/k1"
cat > "$WORK/k1/in.csv" <<'CSV'
region,customer,amount,order_id
NA,alice,100,A1
NA,bob,250,A2
NA,alice,250,A3
EU,carol,50,B1
EU,dave,,B2
EU,dave,75,B3
CSV
cat > "$WORK/k1/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    partition_by: [region]
    order_by:
      - column: amount
        as: number
        order: desc
        null_position: last
      - column: order_id
        as: string
        order: asc
        null_position: last
    method: dense
    into: rnk
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k1/pipe.yaml" 2>"$WORK/k1/err"
EC=$?
EXPECTED='{"region":"NA","customer":"alice","amount":"100","order_id":"A1","rnk":"3"}
{"region":"NA","customer":"bob","amount":"250","order_id":"A2","rnk":"1"}
{"region":"NA","customer":"alice","amount":"250","order_id":"A3","rnk":"2"}
{"region":"EU","customer":"carol","amount":"50","order_id":"B1","rnk":"2"}
{"region":"EU","customer":"dave","amount":"","order_id":"B2","rnk":"3"}
{"region":"EU","customer":"dave","amount":"75","order_id":"B3","rnk":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k1/out.jsonl")" = "$EXPECTED" ] && grep -qE '^flowctl: processed=6 emitted=6 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/k1/err"; then
  pass "rank dense basic"
else
  fail "rank dense basic" "exit=$EC out=$(cat $WORK/k1/out.jsonl) err=$(cat $WORK/k1/err)"
fi

# ---- rank: method=rank with ties (gaps) ----
case_start "rank: method=rank gaps with ties"
mkdir -p "$WORK/k2"
cat > "$WORK/k2/in.csv" <<'CSV'
id,score
1,90
2,80
3,80
4,80
5,70
CSV
cat > "$WORK/k2/pipe.yaml" <<'YAML'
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
    method: rank
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k2/pipe.yaml" 2>"$WORK/k2/err"
EC=$?
EXPECTED='{"id":"1","score":"90","r":"1"}
{"id":"2","score":"80","r":"2"}
{"id":"3","score":"80","r":"2"}
{"id":"4","score":"80","r":"2"}
{"id":"5","score":"70","r":"5"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k2/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank method=rank gaps"
else
  fail "rank method=rank gaps" "exit=$EC out=$(cat $WORK/k2/out.jsonl) err=$(cat $WORK/k2/err)"
fi

# ---- rank: method=row ignores ties ----
case_start "rank: method=row assigns distinct consecutive"
mkdir -p "$WORK/k3"
cat > "$WORK/k3/in.csv" <<'CSV'
id,score
1,50
2,50
3,50
CSV
cat > "$WORK/k3/pipe.yaml" <<'YAML'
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
    into: rn
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k3/pipe.yaml" 2>"$WORK/k3/err"
EC=$?
EXPECTED='{"id":"1","score":"50","rn":"1"}
{"id":"2","score":"50","rn":"2"}
{"id":"3","score":"50","rn":"3"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k3/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank method=row"
else
  fail "rank method=row" "exit=$EC out=$(cat $WORK/k3/out.jsonl) err=$(cat $WORK/k3/err)"
fi

# ---- rank: empty partition_by (single partition) ----
case_start "rank: empty partition_by all-one-partition"
mkdir -p "$WORK/k4"
cat > "$WORK/k4/in.csv" <<'CSV'
id,v
1,10
2,5
3,20
CSV
cat > "$WORK/k4/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: v
        as: number
        order: asc
        null_position: last
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k4/pipe.yaml" 2>"$WORK/k4/err"
EC=$?
EXPECTED='{"id":"1","v":"10","r":"2"}
{"id":"2","v":"5","r":"1"}
{"id":"3","v":"20","r":"3"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k4/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank empty partition_by"
else
  fail "rank empty partition_by" "exit=$EC out=$(cat $WORK/k4/out.jsonl) err=$(cat $WORK/k4/err)"
fi

# ---- rank: order_by required ----
case_start "rank: missing order_by is config error"
mkdir -p "$WORK/k5"
cat > "$WORK/k5/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k5/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k5/pipe.yaml" 2>"$WORK/k5/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank' "$WORK/k5/err"; then
  pass "rank missing order_by"
else
  fail "rank missing order_by" "exit=$EC err=$(cat $WORK/k5/err)"
fi

# ---- rank: into required ----
case_start "rank: missing into is config error"
mkdir -p "$WORK/k6"
cat > "$WORK/k6/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k6/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k6/pipe.yaml" 2>"$WORK/k6/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank' "$WORK/k6/err"; then
  pass "rank missing into"
else
  fail "rank missing into" "exit=$EC err=$(cat $WORK/k6/err)"
fi

# ---- rank: into already present is hard error ----
case_start "rank: into already on input is hard error"
mkdir -p "$WORK/k7"
cat > "$WORK/k7/in.csv" <<'CSV'
id,score,rnk
1,10,pre
2,20,pre
CSV
cat > "$WORK/k7/pipe.yaml" <<'YAML'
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
    into: rnk
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k7/pipe.yaml" 2>"$WORK/k7/err"
EC=$?
if [ "$EC" != "0" ] && grep -qE '^flowctl: rank:' "$WORK/k7/err"; then
  pass "rank into already present"
else
  fail "rank into already present" "exit=$EC err=$(cat $WORK/k7/err)"
fi

# ---- rank: non-parseable numeric order_by aborts ----
case_start "rank: non-numeric order_by value aborts"
mkdir -p "$WORK/k8"
cat > "$WORK/k8/in.csv" <<'CSV'
id,score
1,10
2,abc
3,20
CSV
cat > "$WORK/k8/pipe.yaml" <<'YAML'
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
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k8/pipe.yaml" 2>"$WORK/k8/err"
EC=$?
if [ "$EC" != "0" ] && grep -qE '^flowctl: rank:' "$WORK/k8/err"; then
  pass "rank non-numeric aborts"
else
  fail "rank non-numeric aborts" "exit=$EC err=$(cat $WORK/k8/err)"
fi

# ---- rank: skip_nulls true ----
case_start "rank: skip_nulls true leaves sentinel rows unchanged"
mkdir -p "$WORK/k9"
cat > "$WORK/k9/in.csv" <<'CSV'
id,score
1,10
2,
3,20
4,
CSV
cat > "$WORK/k9/pipe.yaml" <<'YAML'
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
    method: dense
    into: r
    skip_nulls: "true"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k9/pipe.yaml" 2>"$WORK/k9/err"
EC=$?
EXPECTED='{"id":"1","score":"10","r":"1"}
{"id":"2","score":""}
{"id":"3","score":"20","r":"2"}
{"id":"4","score":""}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k9/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank skip_nulls true"
else
  fail "rank skip_nulls true" "exit=$EC out=$(cat $WORK/k9/out.jsonl) err=$(cat $WORK/k9/err)"
fi

# ---- rank: custom start ----
case_start "rank: custom start value"
mkdir -p "$WORK/k10"
cat > "$WORK/k10/in.csv" <<'CSV'
id,v
1,1
2,2
3,3
CSV
cat > "$WORK/k10/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: v
        as: number
        order: asc
        null_position: last
    method: dense
    into: r
    start: "10"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k10/pipe.yaml" 2>"$WORK/k10/err"
EC=$?
EXPECTED='{"id":"1","v":"1","r":"10"}
{"id":"2","v":"2","r":"11"}
{"id":"3","v":"3","r":"12"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k10/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank custom start"
else
  fail "rank custom start" "exit=$EC out=$(cat $WORK/k10/out.jsonl) err=$(cat $WORK/k10/err)"
fi

# ---- rank: two partitions with different sorts ----
case_start "rank: two partitions isolated"
mkdir -p "$WORK/k11"
cat > "$WORK/k11/in.csv" <<'CSV'
g,id,v
A,1,100
B,2,50
A,3,200
B,4,150
A,5,50
CSV
cat > "$WORK/k11/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    partition_by: [g]
    order_by:
      - column: v
        as: number
        order: desc
        null_position: last
    method: dense
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k11/pipe.yaml" 2>"$WORK/k11/err"
EC=$?
EXPECTED='{"g":"A","id":"1","v":"100","r":"2"}
{"g":"B","id":"2","v":"50","r":"2"}
{"g":"A","id":"3","v":"200","r":"1"}
{"g":"B","id":"4","v":"150","r":"1"}
{"g":"A","id":"5","v":"50","r":"3"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k11/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank two partitions"
else
  fail "rank two partitions" "exit=$EC out=$(cat $WORK/k11/out.jsonl) err=$(cat $WORK/k11/err)"
fi

# ---- rank: invalid method is config error ----
case_start "rank: invalid method config error"
mkdir -p "$WORK/k12"
cat > "$WORK/k12/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k12/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    method: fancy
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k12/pipe.yaml" 2>"$WORK/k12/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank' "$WORK/k12/err"; then
  pass "rank invalid method"
else
  fail "rank invalid method" "exit=$EC err=$(cat $WORK/k12/err)"
fi

# ---- rank: composition with filter and project ----
case_start "rank: composition with filter and project"
mkdir -p "$WORK/k13"
cat > "$WORK/k13/in.csv" <<'CSV'
id,score,status
1,10,active
2,5,inactive
3,20,active
4,15,active
CSV
cat > "$WORK/k13/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: active
  - type: rank
    order_by:
      - column: score
        as: number
        order: desc
        null_position: last
    method: dense
    into: rnk
  - type: project
    columns: [id, rnk]
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k13/pipe.yaml" 2>"$WORK/k13/err"
EC=$?
EXPECTED='{"id":"1","rnk":"3"}
{"id":"3","rnk":"1"}
{"id":"4","rnk":"2"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k13/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank composition"
else
  fail "rank composition" "exit=$EC out=$(cat $WORK/k13/out.jsonl) err=$(cat $WORK/k13/err)"
fi

# ---- rank: two-key order_by disambiguates ties ----
case_start "rank: multi-key order_by disambiguates"
mkdir -p "$WORK/k14"
cat > "$WORK/k14/in.csv" <<'CSV'
id,score,name
1,10,bob
2,10,alice
3,20,carol
CSV
cat > "$WORK/k14/pipe.yaml" <<'YAML'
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
      - column: name
        as: string
        order: asc
        null_position: last
    method: dense
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k14/pipe.yaml" 2>"$WORK/k14/err"
EC=$?
EXPECTED='{"id":"1","score":"10","name":"bob","r":"3"}
{"id":"2","score":"10","name":"alice","r":"2"}
{"id":"3","score":"20","name":"carol","r":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k14/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank multi-key order_by"
else
  fail "rank multi-key order_by" "exit=$EC out=$(cat $WORK/k14/out.jsonl) err=$(cat $WORK/k14/err)"
fi

# ---- rank: missing partition_by column aborts ----
case_start "rank: missing partition_by column aborts (ndjson)"
mkdir -p "$WORK/k15"
cat > "$WORK/k15/in.jsonl" <<'JSONL'
{"id":"1","region":"NA","v":"10"}
{"id":"2","v":"20"}
JSONL
cat > "$WORK/k15/pipe.yaml" <<'YAML'
input:
  path: in.jsonl
  format: ndjson
stages:
  - type: rank
    partition_by: [region]
    order_by:
      - column: v
        as: number
        order: asc
        null_position: last
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k15/pipe.yaml" 2>"$WORK/k15/err"
EC=$?
if [ "$EC" != "0" ] && grep -qE '^flowctl: rank:' "$WORK/k15/err"; then
  pass "rank missing partition_by column"
else
  fail "rank missing partition_by column" "exit=$EC err=$(cat $WORK/k15/err)"
fi

# ---- rank: unquoted start and skip_nulls (yaml bool/int) ----
case_start "rank: unquoted start and skip_nulls parse correctly"
mkdir -p "$WORK/k16"
cat > "$WORK/k16/in.csv" <<'CSV'
id,score
1,10
2,
3,20
CSV
cat > "$WORK/k16/pipe.yaml" <<'YAML'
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
    method: dense
    into: r
    start: 5
    skip_nulls: true
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k16/pipe.yaml" 2>"$WORK/k16/err"
EC=$?
EXPECTED='{"id":"1","score":"10","r":"5"}
{"id":"2","score":""}
{"id":"3","score":"20","r":"6"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k16/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank unquoted start+skip_nulls"
else
  fail "rank unquoted start+skip_nulls" "exit=$EC out=$(cat $WORK/k16/out.jsonl) err=$(cat $WORK/k16/err)"
fi

# ---- rank: null_position=first places sentinels ahead ----
case_start "rank: null_position=first"
mkdir -p "$WORK/k17"
cat > "$WORK/k17/in.csv" <<'CSV'
id,score
1,10
2,
3,20
4,
CSV
cat > "$WORK/k17/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: score
        as: number
        order: asc
        null_position: first
    method: dense
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k17/pipe.yaml" 2>"$WORK/k17/err"
EC=$?
EXPECTED='{"id":"1","score":"10","r":"2"}
{"id":"2","score":"","r":"1"}
{"id":"3","score":"20","r":"3"}
{"id":"4","score":"","r":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k17/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank null_position=first"
else
  fail "rank null_position=first" "exit=$EC out=$(cat $WORK/k17/out.jsonl) err=$(cat $WORK/k17/err)"
fi

# ---- rank: null_position missing is config error ----
case_start "rank: null_position required"
mkdir -p "$WORK/k18"
cat > "$WORK/k18/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k18/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k18/pipe.yaml" 2>"$WORK/k18/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*null_position' "$WORK/k18/err"; then
  pass "rank null_position required"
else
  fail "rank null_position required" "exit=$EC err=$(cat $WORK/k18/err)"
fi

# ---- rank: method=percent basic, ties, rounding ----
case_start "rank: method=percent basic"
mkdir -p "$WORK/k19"
cat > "$WORK/k19/in.csv" <<'CSV'
id,score
1,10
2,20
3,30
4,40
CSV
cat > "$WORK/k19/pipe.yaml" <<'YAML'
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
    method: percent
    into: p
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k19/pipe.yaml" 2>"$WORK/k19/err"
EC=$?
EXPECTED='{"id":"1","score":"10","p":"0.000000"}
{"id":"2","score":"20","p":"0.333333"}
{"id":"3","score":"30","p":"0.666667"}
{"id":"4","score":"40","p":"1.000000"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k19/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank percent basic"
else
  fail "rank percent basic" "exit=$EC out=$(cat $WORK/k19/out.jsonl) err=$(cat $WORK/k19/err)"
fi

# ---- rank: method=percent with ties (tied records share percent) ----
case_start "rank: method=percent ties"
mkdir -p "$WORK/k20"
cat > "$WORK/k20/in.csv" <<'CSV'
id,score
1,10
2,20
3,20
4,30
CSV
cat > "$WORK/k20/pipe.yaml" <<'YAML'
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
    method: percent
    into: p
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k20/pipe.yaml" 2>"$WORK/k20/err"
EC=$?
# ranks under classic rank() = 1,2,2,4 → (r-1)/(n-1) with n=4 → 0, 1/3, 1/3, 1
EXPECTED='{"id":"1","score":"10","p":"0.000000"}
{"id":"2","score":"20","p":"0.333333"}
{"id":"3","score":"20","p":"0.333333"}
{"id":"4","score":"30","p":"1.000000"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k20/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank percent ties"
else
  fail "rank percent ties" "exit=$EC out=$(cat $WORK/k20/out.jsonl) err=$(cat $WORK/k20/err)"
fi

# ---- rank: percent with start is config error ----
case_start "rank: percent + start is config error"
mkdir -p "$WORK/k21"
cat > "$WORK/k21/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k21/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    method: percent
    into: p
    start: 5
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k21/pipe.yaml" 2>"$WORK/k21/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*percent' "$WORK/k21/err"; then
  pass "rank percent + start rejected"
else
  fail "rank percent + start rejected" "exit=$EC err=$(cat $WORK/k21/err)"
fi

# ---- rank: percent single-record partition → 0.000000 ----
case_start "rank: percent single-record partitions"
mkdir -p "$WORK/k22"
cat > "$WORK/k22/in.csv" <<'CSV'
g,v
A,1
B,1
C,1
CSV
cat > "$WORK/k22/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    partition_by: [g]
    order_by:
      - column: v
        as: number
        order: asc
        null_position: last
    method: percent
    into: p
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k22/pipe.yaml" 2>"$WORK/k22/err"
EC=$?
EXPECTED='{"g":"A","v":"1","p":"0.000000"}
{"g":"B","v":"1","p":"0.000000"}
{"g":"C","v":"1","p":"0.000000"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k22/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank percent singletons"
else
  fail "rank percent singletons" "exit=$EC out=$(cat $WORK/k22/out.jsonl) err=$(cat $WORK/k22/err)"
fi

# ---- rank: emit_peers writes peer counts, including ties ----
case_start "rank: emit_peers counts ties"
mkdir -p "$WORK/k23"
cat > "$WORK/k23/in.csv" <<'CSV'
id,score
1,10
2,20
3,20
4,20
5,30
CSV
cat > "$WORK/k23/pipe.yaml" <<'YAML'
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
    emit_peers: peers
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k23/pipe.yaml" 2>"$WORK/k23/err"
EC=$?
EXPECTED='{"id":"1","score":"10","r":"3","peers":"1"}
{"id":"2","score":"20","r":"2","peers":"3"}
{"id":"3","score":"20","r":"2","peers":"3"}
{"id":"4","score":"20","r":"2","peers":"3"}
{"id":"5","score":"30","r":"1","peers":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k23/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank emit_peers ties"
else
  fail "rank emit_peers ties" "exit=$EC out=$(cat $WORK/k23/out.jsonl) err=$(cat $WORK/k23/err)"
fi

# ---- rank: emit_peers with row method is always 1 ----
case_start "rank: emit_peers+row always 1"
mkdir -p "$WORK/k24"
cat > "$WORK/k24/in.csv" <<'CSV'
id,score
1,5
2,5
3,5
CSV
cat > "$WORK/k24/pipe.yaml" <<'YAML'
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
    into: rn
    emit_peers: pc
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k24/pipe.yaml" 2>"$WORK/k24/err"
EC=$?
EXPECTED='{"id":"1","score":"5","rn":"1","pc":"1"}
{"id":"2","score":"5","rn":"2","pc":"1"}
{"id":"3","score":"5","rn":"3","pc":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k24/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank emit_peers+row"
else
  fail "rank emit_peers+row" "exit=$EC out=$(cat $WORK/k24/out.jsonl) err=$(cat $WORK/k24/err)"
fi

# ---- rank: emit_peers == into is config error ----
case_start "rank: emit_peers cannot equal into"
mkdir -p "$WORK/k25"
cat > "$WORK/k25/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k25/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    into: r
    emit_peers: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k25/pipe.yaml" 2>"$WORK/k25/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*emit_peers' "$WORK/k25/err"; then
  pass "rank emit_peers==into rejected"
else
  fail "rank emit_peers==into rejected" "exit=$EC err=$(cat $WORK/k25/err)"
fi

# ---- rank: emit_peers already present on input is hard error ----
case_start "rank: emit_peers column already present"
mkdir -p "$WORK/k26"
cat > "$WORK/k26/in.csv" <<'CSV'
id,score,pc
1,10,x
2,20,x
CSV
cat > "$WORK/k26/pipe.yaml" <<'YAML'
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
    into: r
    emit_peers: pc
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k26/pipe.yaml" 2>"$WORK/k26/err"
EC=$?
if [ "$EC" != "0" ] && grep -qE '^flowctl: rank:' "$WORK/k26/err"; then
  pass "rank emit_peers already present"
else
  fail "rank emit_peers already present" "exit=$EC err=$(cat $WORK/k26/err)"
fi

# ---- rank: null_position=first + desc order ----
case_start "rank: null_position=first overrides desc"
mkdir -p "$WORK/k27"
cat > "$WORK/k27/in.csv" <<'CSV'
id,score
1,10
2,
3,30
CSV
cat > "$WORK/k27/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: score
        as: number
        order: desc
        null_position: first
    method: rank
    into: r
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k27/pipe.yaml" 2>"$WORK/k27/err"
EC=$?
# sentinel first → rank 1; then 30 rank 2; then 10 rank 3
EXPECTED='{"id":"1","score":"10","r":"3"}
{"id":"2","score":"","r":"1"}
{"id":"3","score":"30","r":"2"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k27/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank null_position=first desc"
else
  fail "rank null_position=first desc" "exit=$EC out=$(cat $WORK/k27/out.jsonl) err=$(cat $WORK/k27/err)"
fi

# ---- rank: percent with partition and emit_peers ----
case_start "rank: percent+partition+emit_peers composition"
mkdir -p "$WORK/k28"
cat > "$WORK/k28/in.csv" <<'CSV'
g,id,v
A,1,10
A,2,20
A,3,30
A,4,30
B,5,5
B,6,15
CSV
cat > "$WORK/k28/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    partition_by: [g]
    order_by:
      - column: v
        as: number
        order: asc
        null_position: last
    method: percent
    into: p
    emit_peers: peers
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k28/pipe.yaml" 2>"$WORK/k28/err"
EC=$?
# A: classic ranks=1,2,3,3; n=4 -> (r-1)/3: 0, 0.333333, 0.666667, 0.666667; peers 1,1,2,2
# B: classic=1,2; n=2 -> 0, 1; peers 1,1
EXPECTED='{"g":"A","id":"1","v":"10","p":"0.000000","peers":"1"}
{"g":"A","id":"2","v":"20","p":"0.333333","peers":"1"}
{"g":"A","id":"3","v":"30","p":"0.666667","peers":"2"}
{"g":"A","id":"4","v":"30","p":"0.666667","peers":"2"}
{"g":"B","id":"5","v":"5","p":"0.000000","peers":"1"}
{"g":"B","id":"6","v":"15","p":"1.000000","peers":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k28/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank percent+partition+peers"
else
  fail "rank percent+partition+peers" "exit=$EC out=$(cat $WORK/k28/out.jsonl) err=$(cat $WORK/k28/err)"
fi

# ---- rank: reset_on splits by category in sorted order ----
case_start "rank: reset_on splits runs"
mkdir -p "$WORK/k29"
cat > "$WORK/k29/in.csv" <<'CSV'
id,cat,score
1,A,10
2,B,20
3,A,30
4,B,40
5,A,50
6,B,60
CSV
cat > "$WORK/k29/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: cat
        as: string
        order: asc
        null_position: last
      - column: score
        as: number
        order: asc
        null_position: last
    method: dense
    into: r
    reset_on: cat
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k29/pipe.yaml" 2>"$WORK/k29/err"
EC=$?
# Sorted order (cat asc, score asc): (A,10),(A,30),(A,50),(B,20),(B,40),(B,60)
# Runs by cat: A run ranks 1,2,3; B run restarts 1,2,3
# Input ingest: id=1→1, id=2→1, id=3→2, id=4→2, id=5→3, id=6→3
EXPECTED='{"id":"1","cat":"A","score":"10","r":"1"}
{"id":"2","cat":"B","score":"20","r":"1"}
{"id":"3","cat":"A","score":"30","r":"2"}
{"id":"4","cat":"B","score":"40","r":"2"}
{"id":"5","cat":"A","score":"50","r":"3"}
{"id":"6","cat":"B","score":"60","r":"3"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k29/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank reset_on runs"
else
  fail "rank reset_on runs" "exit=$EC out=$(cat $WORK/k29/out.jsonl) err=$(cat $WORK/k29/err)"
fi

# ---- rank: reset_on with percent is config error ----
case_start "rank: reset_on + percent is config error"
mkdir -p "$WORK/k30"
cat > "$WORK/k30/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k30/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    method: percent
    into: p
    reset_on: a
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k30/pipe.yaml" 2>"$WORK/k30/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*reset_on' "$WORK/k30/err"; then
  pass "rank reset_on+percent rejected"
else
  fail "rank reset_on+percent rejected" "exit=$EC err=$(cat $WORK/k30/err)"
fi

# ---- rank: bounds accepts in-range ranks ----
case_start "rank: bounds in-range"
mkdir -p "$WORK/k31"
cat > "$WORK/k31/in.csv" <<'CSV'
id,score
1,10
2,20
3,30
CSV
cat > "$WORK/k31/pipe.yaml" <<'YAML'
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
    method: dense
    into: r
    bounds:
      min: 1
      max: 3
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k31/pipe.yaml" 2>"$WORK/k31/err"
EC=$?
EXPECTED='{"id":"1","score":"10","r":"1"}
{"id":"2","score":"20","r":"2"}
{"id":"3","score":"30","r":"3"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k31/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank bounds in-range"
else
  fail "rank bounds in-range" "exit=$EC out=$(cat $WORK/k31/out.jsonl) err=$(cat $WORK/k31/err)"
fi

# ---- rank: bounds rejects out-of-range ranks ----
case_start "rank: bounds out-of-range aborts"
mkdir -p "$WORK/k32"
cat > "$WORK/k32/in.csv" <<'CSV'
id,score
1,10
2,20
3,30
4,40
5,50
CSV
cat > "$WORK/k32/pipe.yaml" <<'YAML'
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
    method: dense
    into: r
    bounds:
      min: 1
      max: 3
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k32/pipe.yaml" 2>"$WORK/k32/err"
EC=$?
if [ "$EC" != "0" ] && grep -qE '^flowctl: rank: rank [0-9]+ out of bounds' "$WORK/k32/err"; then
  pass "rank bounds out-of-range abort"
else
  fail "rank bounds out-of-range abort" "exit=$EC err=$(cat $WORK/k32/err)"
fi

# ---- rank: bounds with percent is config error ----
case_start "rank: bounds + percent is config error"
mkdir -p "$WORK/k33"
cat > "$WORK/k33/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k33/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    method: percent
    into: p
    bounds:
      min: 0
      max: 1
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k33/pipe.yaml" 2>"$WORK/k33/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*bounds' "$WORK/k33/err"; then
  pass "rank bounds+percent rejected"
else
  fail "rank bounds+percent rejected" "exit=$EC err=$(cat $WORK/k33/err)"
fi

# ---- rank: bounds missing min is config error ----
case_start "rank: bounds missing min"
mkdir -p "$WORK/k34"
cat > "$WORK/k34/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k34/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    into: r
    bounds:
      max: 5
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k34/pipe.yaml" 2>"$WORK/k34/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*bounds.*min' "$WORK/k34/err"; then
  pass "rank bounds missing min"
else
  fail "rank bounds missing min" "exit=$EC err=$(cat $WORK/k34/err)"
fi

# ---- rank: bounds max<min is config error ----
case_start "rank: bounds max < min"
mkdir -p "$WORK/k35"
cat > "$WORK/k35/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/k35/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    order_by:
      - column: b
        as: number
        order: asc
        null_position: last
    into: r
    bounds:
      min: 10
      max: 5
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k35/pipe.yaml" 2>"$WORK/k35/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*rank.*bounds' "$WORK/k35/err"; then
  pass "rank bounds max<min"
else
  fail "rank bounds max<min" "exit=$EC err=$(cat $WORK/k35/err)"
fi

# ---- rank: reset_on with partition and method=rank ----
case_start "rank: reset_on + partition + method=rank"
mkdir -p "$WORK/k36"
cat > "$WORK/k36/in.csv" <<'CSV'
g,cat,v
X,A,1
X,A,1
X,B,10
X,B,20
Y,A,5
Y,B,5
CSV
cat > "$WORK/k36/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: rank
    partition_by: [g]
    order_by:
      - column: cat
        as: string
        order: asc
        null_position: last
      - column: v
        as: number
        order: asc
        null_position: last
    method: rank
    into: r
    reset_on: cat
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/k36/pipe.yaml" 2>"$WORK/k36/err"
EC=$?
# X partition sorted: (A,1),(A,1),(B,10),(B,20)
#   Runs by cat: A run → rank 1,1 ; B run restart → 1,2
# Y partition sorted: (A,5),(B,5)
#   Runs by cat: A→1 ; B→1
# Input ingest maps: X,A,1 →1; X,A,1 →1; X,B,10 →1; X,B,20 →2; Y,A,5 →1; Y,B,5 →1
EXPECTED='{"g":"X","cat":"A","v":"1","r":"1"}
{"g":"X","cat":"A","v":"1","r":"1"}
{"g":"X","cat":"B","v":"10","r":"1"}
{"g":"X","cat":"B","v":"20","r":"2"}
{"g":"Y","cat":"A","v":"5","r":"1"}
{"g":"Y","cat":"B","v":"5","r":"1"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/k36/out.jsonl")" = "$EXPECTED" ]; then
  pass "rank reset_on+partition"
else
  fail "rank reset_on+partition" "exit=$EC out=$(cat $WORK/k36/out.jsonl) err=$(cat $WORK/k36/err)"
fi

# ---- final summary ----
echo ""
echo "===================="
echo "Total: $TOTAL  Passed: $PASSED  Failed: $((TOTAL - PASSED))"
if [ -n "$FAILED_CASES" ]; then echo -e "Failed cases:$FAILED_CASES"; fi

if [ "$PASSED" = "$TOTAL" ]; then
  echo 1 > /logs/verifier/reward.txt
else
  echo 0 > /logs/verifier/reward.txt
fi
