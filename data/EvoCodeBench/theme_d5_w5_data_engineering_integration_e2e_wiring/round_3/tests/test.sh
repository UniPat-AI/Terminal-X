#!/bin/bash
# Round 3 cumulative test. Verifies that round-1 + round-2 behaviours still
# work AND the new `join` stage behaves per instruction.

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

SUMMARY_RE='^flowctl: processed=[0-9]+ emitted=[0-9]+ dropped_nonnumeric=[0-9]+ dropped_missing=[0-9]+$'

# ---- binary present / buildable ----
case_start "binary present or buildable"
if [ ! -x /app/flowctl ]; then
  (cd /app && go build -o /app/flowctl ./cmd/flowctl) >"$WORK/build.log" 2>&1
fi
if [ -x /app/flowctl ]; then
  pass "flowctl binary exists"
else
  fail "flowctl binary exists" "not built; see $WORK/build.log"
fi

# ---- regression: csv identity pass-through still works ----
case_start "regression: csv identity"
mkdir -p "$WORK/a"
cat > "$WORK/a/in.csv" <<'CSV'
id,name
1,alpha
2,beta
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
/app/flowctl run --config "$WORK/a/pipe.yaml" 2>"$WORK/a/err"
EC=$?
EXP='{"id":"1","name":"alpha"}
{"id":"2","name":"beta"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/a/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=2 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/a/err"; then
  pass "csv identity"
else
  fail "csv identity" "exit=$EC got=$(cat $WORK/a/out.jsonl 2>/dev/null) err=$(cat $WORK/a/err)"
fi

# ---- regression: filter+sort+project still works (round-1) ----
case_start "regression: filter+sort+project"
mkdir -p "$WORK/r1"
cat > "$WORK/r1/in.csv" <<'CSV'
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
CSV
cat > "$WORK/r1/pipe.yaml" <<'YAML'
input:
  path: in.csv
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
/app/flowctl run --config "$WORK/r1/pipe.yaml" 2>"$WORK/r1/err"
EC=$?
EXP='{"order_id":"1003","buyer":"carol","amount":"120.00"}
{"order_id":"1001","buyer":"alice","amount":"42.50"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/r1/out.jsonl)" = "$EXP" ]; then
  pass "regression filter+sort+project"
else
  fail "regression filter+sort+project" "exit=$EC got=$(cat $WORK/r1/out.jsonl 2>/dev/null)"
fi

# ---- regression: round-2 group count+sum+avg ----
case_start "regression: group count+sum+avg"
mkdir -p "$WORK/g"
cat > "$WORK/g/in.csv" <<'CSV'
id,status,amount
1,paid,10
2,paid,30
3,pending,5
4,paid,20
5,pending,15
CSV
cat > "$WORK/g/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [status]
    aggregates:
      - as: n
        op: count
      - as: total
        op: sum
        column: amount
      - as: avg_amount
        op: avg
        column: amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/g/pipe.yaml" 2>"$WORK/g/err"
EC=$?
EXP='{"status":"paid","n":"3","total":"60","avg_amount":"20"}
{"status":"pending","n":"2","total":"20","avg_amount":"10"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/g/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/g/err"; then
  pass "regression group"
else
  fail "regression group" "exit=$EC got=$(cat $WORK/g/out.jsonl 2>/dev/null) err=$(cat $WORK/g/err)"
fi

# ---- regression: sqlite input ----
case_start "regression: sqlite input"
mkdir -p "$WORK/s"
sqlite3 "$WORK/s/db.sqlite" <<'SQL'
CREATE TABLE items (id INTEGER, name TEXT, price REAL, note TEXT);
INSERT INTO items VALUES (1, 'apple', 1.5, NULL);
INSERT INTO items VALUES (2, 'banana', 3.0, 'fresh');
SQL
cat > "$WORK/s/pipe.yaml" <<'YAML'
input:
  path: db.sqlite
  format: sqlite
  query: "SELECT id, name, price, note FROM items ORDER BY id"
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/s/pipe.yaml" 2>"$WORK/s/err"
EC=$?
EXP='{"id":"1","name":"apple","price":"1.5","note":""}
{"id":"2","name":"banana","price":"3","note":"fresh"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/s/out.jsonl)" = "$EXP" ]; then
  pass "regression sqlite input"
else
  fail "regression sqlite input" "exit=$EC got=$(cat $WORK/s/out.jsonl 2>/dev/null) err=$(cat $WORK/s/err)"
fi

# ---- NEW: join left basic (instruction example) ----
case_start "join left basic (instruction example)"
mkdir -p "$WORK/jl"
cat > "$WORK/jl/orders.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,carol,120.00
1004,alice,5.00
CSV
cat > "$WORK/jl/customers.csv" <<'CSV'
customer,tier,region
alice,gold,US
bob,silver,EU
CSV
cat > "$WORK/jl/pipe.yaml" <<'YAML'
input:
  path: orders.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [customer]
    right:
      input:
        path: customers.csv
        format: csv
      select: [customer, tier, region]
      prefix: "c_"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jl/pipe.yaml" 2>"$WORK/jl/err"
EC=$?
EXP='{"order_id":"1001","customer":"alice","amount":"42.50","c_tier":"gold","c_region":"US"}
{"order_id":"1002","customer":"bob","amount":"17.00","c_tier":"silver","c_region":"EU"}
{"order_id":"1003","customer":"carol","amount":"120.00","c_tier":"","c_region":""}
{"order_id":"1004","customer":"alice","amount":"5.00","c_tier":"gold","c_region":"US"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jl/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=4 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jl/err"; then
  pass "join left basic"
else
  fail "join left basic" "exit=$EC got=$(cat $WORK/jl/out.jsonl 2>/dev/null) err=$(cat $WORK/jl/err)"
fi

# ---- NEW: join inner drops non-matches ----
case_start "join inner drops non-matches"
mkdir -p "$WORK/ji"
cat > "$WORK/ji/orders.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,carol,120.00
1004,alice,5.00
CSV
cat > "$WORK/ji/customers.csv" <<'CSV'
customer,tier,region
alice,gold,US
bob,silver,EU
CSV
cat > "$WORK/ji/pipe.yaml" <<'YAML'
input:
  path: orders.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [customer]
    right:
      input:
        path: customers.csv
        format: csv
      select: [customer, tier, region]
      prefix: "c_"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/ji/pipe.yaml" 2>"$WORK/ji/err"
EC=$?
EXP='{"order_id":"1001","customer":"alice","amount":"42.50","c_tier":"gold","c_region":"US"}
{"order_id":"1002","customer":"bob","amount":"17.00","c_tier":"silver","c_region":"EU"}
{"order_id":"1004","customer":"alice","amount":"5.00","c_tier":"gold","c_region":"US"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/ji/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/ji/err"; then
  pass "join inner drops non-matches"
else
  fail "join inner drops non-matches" "exit=$EC got=$(cat $WORK/ji/out.jsonl 2>/dev/null) err=$(cat $WORK/ji/err)"
fi

# ---- NEW: join multi-match expansion preserves right ingest order ----
case_start "join multi-match expansion"
mkdir -p "$WORK/jm"
cat > "$WORK/jm/left.csv" <<'CSV'
id,cust
1,alice
2,bob
CSV
cat > "$WORK/jm/right.csv" <<'CSV'
cust,order
alice,A1
alice,A2
bob,B1
alice,A3
CSV
cat > "$WORK/jm/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jm/pipe.yaml" 2>"$WORK/jm/err"
EC=$?
EXP='{"id":"1","cust":"alice","order":"A1"}
{"id":"1","cust":"alice","order":"A2"}
{"id":"1","cust":"alice","order":"A3"}
{"id":"2","cust":"bob","order":"B1"}'
# processed counts left records (2), emitted counts output rows (4)
if [ "$EC" = "0" ] && [ "$(cat $WORK/jm/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=2 emitted=4 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jm/err"; then
  pass "join multi-match expansion"
else
  fail "join multi-match expansion" "exit=$EC got=$(cat $WORK/jm/out.jsonl 2>/dev/null) err=$(cat $WORK/jm/err)"
fi

# ---- NEW: join no select keeps all right columns (non-on ones) ----
case_start "join no select keeps all"
mkdir -p "$WORK/jns"
cat > "$WORK/jns/left.csv" <<'CSV'
id,cust
1,alice
CSV
cat > "$WORK/jns/right.csv" <<'CSV'
cust,a,b,c
alice,1,2,3
CSV
cat > "$WORK/jns/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jns/pipe.yaml" 2>"$WORK/jns/err"
EC=$?
EXP='{"id":"1","cust":"alice","a":"1","b":"2","c":"3"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jns/out.jsonl)" = "$EXP" ]; then
  pass "join no select keeps all"
else
  fail "join no select keeps all" "exit=$EC got=$(cat $WORK/jns/out.jsonl 2>/dev/null) err=$(cat $WORK/jns/err)"
fi

# ---- NEW: join with prefix applied, on-columns not renamed ----
case_start "join prefix applied on non-on only"
mkdir -p "$WORK/jp"
cat > "$WORK/jp/left.csv" <<'CSV'
id,cust
1,alice
CSV
cat > "$WORK/jp/right.csv" <<'CSV'
cust,tier
alice,gold
CSV
cat > "$WORK/jp/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
      prefix: "r_"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jp/pipe.yaml" 2>"$WORK/jp/err"
EC=$?
EXP='{"id":"1","cust":"alice","r_tier":"gold"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jp/out.jsonl)" = "$EXP" ]; then
  pass "join prefix applied on non-on only"
else
  fail "join prefix applied on non-on only" "exit=$EC got=$(cat $WORK/jp/out.jsonl 2>/dev/null) err=$(cat $WORK/jp/err)"
fi

# ---- NEW: join right.select subsets columns and missing -> "" ----
case_start "join right.select subsets + missing empty"
mkdir -p "$WORK/jss"
cat > "$WORK/jss/left.csv" <<'CSV'
id,cust
1,alice
CSV
cat > "$WORK/jss/right.csv" <<'CSV'
cust,tier,region,note
alice,gold,US,hi
CSV
cat > "$WORK/jss/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
      select: [cust, tier, nonexistent]
      prefix: ""
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jss/pipe.yaml" 2>"$WORK/jss/err"
EC=$?
EXP='{"id":"1","cust":"alice","tier":"gold","nonexistent":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jss/out.jsonl)" = "$EXP" ]; then
  pass "join right.select subsets + missing empty"
else
  fail "join right.select subsets + missing empty" "exit=$EC got=$(cat $WORK/jss/out.jsonl 2>/dev/null) err=$(cat $WORK/jss/err)"
fi

# ---- NEW: join multi-column on ----
case_start "join multi-column on"
mkdir -p "$WORK/jmc"
cat > "$WORK/jmc/left.csv" <<'CSV'
id,region,cust
1,US,alice
2,EU,alice
3,US,bob
CSV
cat > "$WORK/jmc/right.csv" <<'CSV'
region,cust,tier
US,alice,gold
EU,alice,silver
CSV
cat > "$WORK/jmc/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [region, cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jmc/pipe.yaml" 2>"$WORK/jmc/err"
EC=$?
EXP='{"id":"1","region":"US","cust":"alice","tier":"gold"}
{"id":"2","region":"EU","cust":"alice","tier":"silver"}
{"id":"3","region":"US","cust":"bob","tier":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jmc/out.jsonl)" = "$EXP" ]; then
  pass "join multi-column on"
else
  fail "join multi-column on" "exit=$EC got=$(cat $WORK/jmc/out.jsonl 2>/dev/null) err=$(cat $WORK/jmc/err)"
fi

# ---- NEW: join right source ndjson ----
case_start "join right source ndjson"
mkdir -p "$WORK/jrn"
cat > "$WORK/jrn/left.csv" <<'CSV'
id,cust
1,alice
2,bob
CSV
cat > "$WORK/jrn/right.ndjson" <<'JSON'
{"cust":"alice","tier":"gold"}
{"cust":"bob","tier":"silver"}
JSON
cat > "$WORK/jrn/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: right.ndjson
        format: ndjson
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jrn/pipe.yaml" 2>"$WORK/jrn/err"
EC=$?
EXP='{"id":"1","cust":"alice","tier":"gold"}
{"id":"2","cust":"bob","tier":"silver"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jrn/out.jsonl)" = "$EXP" ]; then
  pass "join right source ndjson"
else
  fail "join right source ndjson" "exit=$EC got=$(cat $WORK/jrn/out.jsonl 2>/dev/null) err=$(cat $WORK/jrn/err)"
fi

# ---- NEW: join right source sqlite ----
case_start "join right source sqlite"
mkdir -p "$WORK/jrs"
cat > "$WORK/jrs/left.csv" <<'CSV'
id,cust
1,alice
2,bob
CSV
sqlite3 "$WORK/jrs/right.db" <<'SQL'
CREATE TABLE customers (cust TEXT, tier TEXT);
INSERT INTO customers VALUES ('alice', 'gold');
INSERT INTO customers VALUES ('bob', 'silver');
SQL
cat > "$WORK/jrs/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: right.db
        format: sqlite
        query: "SELECT cust, tier FROM customers"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jrs/pipe.yaml" 2>"$WORK/jrs/err"
EC=$?
EXP='{"id":"1","cust":"alice","tier":"gold"}
{"id":"2","cust":"bob","tier":"silver"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jrs/out.jsonl)" = "$EXP" ]; then
  pass "join right source sqlite"
else
  fail "join right source sqlite" "exit=$EC got=$(cat $WORK/jrs/out.jsonl 2>/dev/null) err=$(cat $WORK/jrs/err)"
fi

# ---- NEW: join missing on column on LEFT aborts ----
case_start "join missing on-column on left aborts"
mkdir -p "$WORK/jol"
cat > "$WORK/jol/left.csv" <<'CSV'
id,other
1,x
CSV
cat > "$WORK/jol/right.csv" <<'CSV'
cust,tier
alice,gold
CSV
cat > "$WORK/jol/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jol/pipe.yaml" 2>"$WORK/jol/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: join:' "$WORK/jol/err"; then
  pass "join missing on-column on left"
else
  fail "join missing on-column on left" "exit=$EC err=$(cat $WORK/jol/err)"
fi

# ---- NEW: join missing on column on RIGHT aborts ----
case_start "join missing on-column on right aborts"
mkdir -p "$WORK/jor"
cat > "$WORK/jor/left.csv" <<'CSV'
id,cust
1,alice
CSV
cat > "$WORK/jor/right.csv" <<'CSV'
other,tier
x,gold
CSV
cat > "$WORK/jor/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jor/pipe.yaml" 2>"$WORK/jor/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: join:' "$WORK/jor/err"; then
  pass "join missing on-column on right"
else
  fail "join missing on-column on right" "exit=$EC err=$(cat $WORK/jor/err)"
fi

# ---- NEW: post-prefix column name collision is config error ----
case_start "join post-prefix column collision"
mkdir -p "$WORK/jcc"
cat > "$WORK/jcc/left.csv" <<'CSV'
id,cust,tier
1,alice,platinum
CSV
cat > "$WORK/jcc/right.csv" <<'CSV'
cust,tier
alice,gold
CSV
cat > "$WORK/jcc/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jcc/pipe.yaml" 2>"$WORK/jcc/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: config: join: column name collision: tier$' "$WORK/jcc/err"; then
  pass "join post-prefix column collision"
else
  fail "join post-prefix column collision" "exit=$EC err=$(cat $WORK/jcc/err)"
fi

# ---- NEW: invalid kind is config error ----
case_start "join invalid kind is config error"
mkdir -p "$WORK/jik"
cat > "$WORK/jik/left.csv" <<'CSV'
id,cust
1,alice
CSV
cat > "$WORK/jik/right.csv" <<'CSV'
cust,tier
alice,gold
CSV
cat > "$WORK/jik/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: outer
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jik/pipe.yaml" 2>"$WORK/jik/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*(join|kind)' "$WORK/jik/err"; then
  pass "join invalid kind is config error"
else
  fail "join invalid kind is config error" "exit=$EC err=$(cat $WORK/jik/err)"
fi

# ---- NEW: empty on list is config error ----
case_start "join empty on is config error"
mkdir -p "$WORK/jeo"
cat > "$WORK/jeo/left.csv" <<'CSV'
id
1
CSV
cat > "$WORK/jeo/right.csv" <<'CSV'
x
1
CSV
cat > "$WORK/jeo/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: []
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jeo/pipe.yaml" 2>"$WORK/jeo/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*(join|on)' "$WORK/jeo/err"; then
  pass "join empty on is config error"
else
  fail "join empty on is config error" "exit=$EC err=$(cat $WORK/jeo/err)"
fi

# ---- NEW: join followed by filter still references original input row ----
case_start "join then filter summary counts"
mkdir -p "$WORK/jtf"
cat > "$WORK/jtf/left.csv" <<'CSV'
id,cust
1,alice
2,bob
CSV
cat > "$WORK/jtf/right.csv" <<'CSV'
cust,amount
alice,10
alice,20
bob,100
CSV
cat > "$WORK/jtf/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
  - type: filter
    where:
      column: amount
      op: ">"
      value: "15"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jtf/pipe.yaml" 2>"$WORK/jtf/err"
EC=$?
# all 3 joined rows survive except alice,10 (amount=10 < 15); so 2 rows kept: alice,20 and bob,100
EXP='{"id":"1","cust":"alice","amount":"20"}
{"id":"2","cust":"bob","amount":"100"}'
# processed=2 (left records), emitted=2, dropped_nonnumeric=0, dropped_missing=0
if [ "$EC" = "0" ] && [ "$(cat $WORK/jtf/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=2 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jtf/err"; then
  pass "join then filter"
else
  fail "join then filter" "exit=$EC got=$(cat $WORK/jtf/out.jsonl 2>/dev/null) err=$(cat $WORK/jtf/err)"
fi

# ---- NEW: join right missing file is input error ----
case_start "join right missing file is input error"
mkdir -p "$WORK/jrm"
cat > "$WORK/jrm/left.csv" <<'CSV'
id,cust
1,alice
CSV
cat > "$WORK/jrm/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: does_not_exist.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jrm/pipe.yaml" 2>"$WORK/jrm/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: input:' "$WORK/jrm/err"; then
  pass "join right missing file"
else
  fail "join right missing file" "exit=$EC err=$(cat $WORK/jrm/err)"
fi

# ---- NEW: left join no matches at all still emits all left rows with empties ----
case_start "join left no matches emits all with empties"
mkdir -p "$WORK/jln"
cat > "$WORK/jln/left.csv" <<'CSV'
id,cust
1,alice
2,bob
CSV
cat > "$WORK/jln/right.csv" <<'CSV'
cust,tier
carol,gold
CSV
cat > "$WORK/jln/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jln/pipe.yaml" 2>"$WORK/jln/err"
EC=$?
EXP='{"id":"1","cust":"alice","tier":""}
{"id":"2","cust":"bob","tier":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jln/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=2 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jln/err"; then
  pass "join left no matches"
else
  fail "join left no matches" "exit=$EC got=$(cat $WORK/jln/out.jsonl 2>/dev/null) err=$(cat $WORK/jln/err)"
fi

# ---- NEW: two join stages chained ----
case_start "two join stages chained"
mkdir -p "$WORK/j2"
cat > "$WORK/j2/left.csv" <<'CSV'
id,cust,product
1,alice,apple
2,bob,banana
CSV
cat > "$WORK/j2/customers.csv" <<'CSV'
cust,tier
alice,gold
bob,silver
CSV
cat > "$WORK/j2/products.csv" <<'CSV'
product,price
apple,1.5
banana,0.3
CSV
cat > "$WORK/j2/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: customers.csv
        format: csv
  - type: join
    kind: left
    on: [product]
    right:
      input:
        path: products.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/j2/pipe.yaml" 2>"$WORK/j2/err"
EC=$?
EXP='{"id":"1","cust":"alice","product":"apple","tier":"gold","price":"1.5"}
{"id":"2","cust":"bob","product":"banana","tier":"silver","price":"0.3"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/j2/out.jsonl)" = "$EXP" ]; then
  pass "two join stages chained"
else
  fail "two join stages chained" "exit=$EC got=$(cat $WORK/j2/out.jsonl 2>/dev/null) err=$(cat $WORK/j2/err)"
fi

# ---- NEW: join then group (expansion counted for group aggregates) ----
case_start "join then group"
mkdir -p "$WORK/jtg"
cat > "$WORK/jtg/orders.csv" <<'CSV'
order_id,cust,amount
1,alice,10
2,alice,20
3,bob,50
CSV
cat > "$WORK/jtg/customers.csv" <<'CSV'
cust,tier
alice,gold
bob,silver
CSV
cat > "$WORK/jtg/pipe.yaml" <<'YAML'
input:
  path: orders.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: customers.csv
        format: csv
  - type: group
    by: [tier]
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
/app/flowctl run --config "$WORK/jtg/pipe.yaml" 2>"$WORK/jtg/err"
EC=$?
EXP='{"tier":"gold","n":"2","total":"30"}
{"tier":"silver","n":"1","total":"50"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jtg/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jtg/err"; then
  pass "join then group"
else
  fail "join then group" "exit=$EC got=$(cat $WORK/jtg/out.jsonl 2>/dev/null) err=$(cat $WORK/jtg/err)"
fi

# ---- NEW: sqlite right renders REAL/NULL/INTEGER identically to top-level input ----
case_start "join sqlite right renders same as top-level"
mkdir -p "$WORK/jsr"
cat > "$WORK/jsr/left.csv" <<'CSV'
id,cust
1,alice
2,bob
3,carol
CSV
sqlite3 "$WORK/jsr/right.db" <<'SQL'
CREATE TABLE t (cust TEXT, score REAL, rank INTEGER, note TEXT);
INSERT INTO t VALUES ('alice', 3.0, 1, NULL);
INSERT INTO t VALUES ('bob', 1.5, 2, 'ok');
INSERT INTO t VALUES ('carol', 0.0, -3, '');
SQL
cat > "$WORK/jsr/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: right.db
        format: sqlite
        query: "SELECT cust, score, rank, note FROM t"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jsr/pipe.yaml" 2>"$WORK/jsr/err"
EC=$?
# REAL 3.0 renders as "3", 1.5 as "1.5", 0.0 as "0"; NULL as "", INTEGER -3 as "-3"
EXP='{"id":"1","cust":"alice","score":"3","rank":"1","note":""}
{"id":"2","cust":"bob","score":"1.5","rank":"2","note":"ok"}
{"id":"3","cust":"carol","score":"0","rank":"-3","note":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jsr/out.jsonl)" = "$EXP" ]; then
  pass "join sqlite right renders same as top-level"
else
  fail "join sqlite right renders same as top-level" "exit=$EC got=$(cat $WORK/jsr/out.jsonl 2>/dev/null) err=$(cat $WORK/jsr/err)"
fi

# ---- NEW: empty on-key left never matches (inner drops) ----
case_start "join empty left on-key drops under inner"
mkdir -p "$WORK/jel"
cat > "$WORK/jel/left.csv" <<'CSV'
id,cust
1,alice
2,
3,bob
CSV
cat > "$WORK/jel/right.csv" <<'CSV'
cust,tier
alice,gold
,mystery
bob,silver
CSV
cat > "$WORK/jel/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: inner
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jel/pipe.yaml" 2>"$WORK/jel/err"
EC=$?
# left row 2 (empty cust) must NOT match even though right has an empty-cust row
EXP='{"id":"1","cust":"alice","tier":"gold"}
{"id":"3","cust":"bob","tier":"silver"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jel/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=3 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jel/err"; then
  pass "join empty left on-key drops under inner"
else
  fail "join empty left on-key drops under inner" "exit=$EC got=$(cat $WORK/jel/out.jsonl 2>/dev/null) err=$(cat $WORK/jel/err)"
fi

# ---- NEW: empty on-key left emits empties under left-join ----
case_start "join empty left on-key emits empties under left"
mkdir -p "$WORK/jell"
cat > "$WORK/jell/left.csv" <<'CSV'
id,cust
1,alice
2,
CSV
cat > "$WORK/jell/right.csv" <<'CSV'
cust,tier
alice,gold
,mystery
CSV
cat > "$WORK/jell/pipe.yaml" <<'YAML'
input:
  path: left.csv
  format: csv
stages:
  - type: join
    kind: left
    on: [cust]
    right:
      input:
        path: right.csv
        format: csv
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/jell/pipe.yaml" 2>"$WORK/jell/err"
EC=$?
# left row 2 (empty cust) must emit one row with empty tier (not match the empty right row)
EXP='{"id":"1","cust":"alice","tier":"gold"}
{"id":"2","cust":"","tier":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/jell/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=2 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/jell/err"; then
  pass "join empty left on-key emits empties under left"
else
  fail "join empty left on-key emits empties under left" "exit=$EC got=$(cat $WORK/jell/out.jsonl 2>/dev/null) err=$(cat $WORK/jell/err)"
fi

# ---- final reward ----
echo ""
echo "=============================="
echo "Round 3: $PASSED / $TOTAL cases passed"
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
