#!/bin/bash
# Round 4 cumulative test. Regression coverage for rounds 1–3 plus the
# round-4 sort correction (missing/empty numeric keys no longer abort)
# and the new `dedup` stage.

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

# ---- regression: csv identity ----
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

# ---- regression: filter+sort+project (round-1) ----
case_start "regression: filter+sort+project"
mkdir -p "$WORK/r1"
cat > "$WORK/r1/in.csv" <<'CSV'
order_id,customer,amount,currency,status
1001,alice,42.50,USD,paid
1002,bob,17.00,USD,pending
1003,carol,120.00,EUR,paid
1004,dave,5.00,USD,paid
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
        as: number
        order: desc
  - type: project
    columns: [order_id, customer, amount]
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/r1/pipe.yaml" 2>"$WORK/r1/err"
EC=$?
EXP='{"order_id":"1003","customer":"carol","amount":"120.00"}
{"order_id":"1001","customer":"alice","amount":"42.50"}
{"order_id":"1004","customer":"dave","amount":"5.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/r1/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/r1/err"; then
  pass "filter+sort+project"
else
  fail "filter+sort+project" "exit=$EC got=$(cat $WORK/r1/out.jsonl 2>/dev/null) err=$(cat $WORK/r1/err)"
fi

# ---- regression: group (round-2) ----
case_start "regression: group by sum"
mkdir -p "$WORK/r2"
cat > "$WORK/r2/in.csv" <<'CSV'
customer,amount
alice,10
bob,5
alice,20
bob,15
CSV
cat > "$WORK/r2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [customer]
    aggregates:
      - as: total
        op: sum
        column: amount
  - type: sort
    keys:
      - column: customer
        as: string
        order: asc
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/r2/pipe.yaml" 2>"$WORK/r2/err"
EC=$?
EXP='{"customer":"alice","total":"30"}
{"customer":"bob","total":"20"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/r2/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/r2/err"; then
  pass "group sum"
else
  fail "group sum" "exit=$EC got=$(cat $WORK/r2/out.jsonl 2>/dev/null) err=$(cat $WORK/r2/err)"
fi

# ---- regression: join left (round-3) ----
case_start "regression: join left"
mkdir -p "$WORK/r3"
cat > "$WORK/r3/orders.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,carol,120.00
CSV
cat > "$WORK/r3/customers.csv" <<'CSV'
customer,tier,region
alice,gold,US
bob,silver,EU
CSV
cat > "$WORK/r3/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/r3/pipe.yaml" 2>"$WORK/r3/err"
EC=$?
EXP='{"order_id":"1001","customer":"alice","amount":"42.50","c_tier":"gold","c_region":"US"}
{"order_id":"1002","customer":"bob","amount":"17.00","c_tier":"silver","c_region":"EU"}
{"order_id":"1003","customer":"carol","amount":"120.00","c_tier":"","c_region":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/r3/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=3 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/r3/err"; then
  pass "join left"
else
  fail "join left" "exit=$EC got=$(cat $WORK/r3/out.jsonl 2>/dev/null) err=$(cat $WORK/r3/err)"
fi

# ---- round-4: sort correction, missing numeric key asc ----
case_start "sort correction: missing numeric key asc"
mkdir -p "$WORK/s1"
cat > "$WORK/s1/in.csv" <<'CSV'
id,score
1,10
2,
3,7
4,20
CSV
cat > "$WORK/s1/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/s1/pipe.yaml" 2>"$WORK/s1/err"
EC=$?
EXP='{"id":"2","score":""}
{"id":"3","score":"7"}
{"id":"1","score":"10"}
{"id":"4","score":"20"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/s1/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=4 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/s1/err"; then
  pass "sort missing asc"
else
  fail "sort missing asc" "exit=$EC got=$(cat $WORK/s1/out.jsonl 2>/dev/null) err=$(cat $WORK/s1/err)"
fi

# ---- round-4: sort correction, missing numeric key desc ----
case_start "sort correction: missing numeric key desc"
mkdir -p "$WORK/s2"
cat > "$WORK/s2/in.csv" <<'CSV'
id,score
1,10
2,
3,7
4,20
CSV
cat > "$WORK/s2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: sort
    keys:
      - column: score
        as: number
        order: desc
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/s2/pipe.yaml" 2>"$WORK/s2/err"
EC=$?
EXP='{"id":"4","score":"20"}
{"id":"1","score":"10"}
{"id":"3","score":"7"}
{"id":"2","score":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/s2/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=4 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/s2/err"; then
  pass "sort missing desc"
else
  fail "sort missing desc" "exit=$EC got=$(cat $WORK/s2/out.jsonl 2>/dev/null) err=$(cat $WORK/s2/err)"
fi

# ---- round-4: sort non-numeric present still aborts ----
case_start "sort: non-numeric present still aborts"
mkdir -p "$WORK/s3"
cat > "$WORK/s3/in.csv" <<'CSV'
id,score
1,10
2,oops
3,7
CSV
cat > "$WORK/s3/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/s3/pipe.yaml" 2>"$WORK/s3/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: sort: ' "$WORK/s3/err"; then
  pass "sort non-numeric aborts"
else
  fail "sort non-numeric aborts" "exit=$EC err=$(cat $WORK/s3/err)"
fi

# ---- round-4: sort missing numeric key with ndjson (absent key) ----
case_start "sort correction: ndjson absent key"
mkdir -p "$WORK/s4"
cat > "$WORK/s4/in.ndjson" <<'ND'
{"id":"1","score":"10"}
{"id":"2"}
{"id":"3","score":"7"}
ND
cat > "$WORK/s4/pipe.yaml" <<'YAML'
input:
  path: in.ndjson
  format: ndjson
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
/app/flowctl run --config "$WORK/s4/pipe.yaml" 2>"$WORK/s4/err"
EC=$?
# id=2 missing key → sentinel → sorts before 7 and 10 under asc.
# output order: 2 (missing), 3 (7), 1 (10). id=2 has no 'score' key so its
# JSON object lacks the key.
EXP='{"id":"2"}
{"id":"3","score":"7"}
{"id":"1","score":"10"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/s4/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=3 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/s4/err"; then
  pass "sort ndjson absent key"
else
  fail "sort ndjson absent key" "exit=$EC got=$(cat $WORK/s4/out.jsonl 2>/dev/null) err=$(cat $WORK/s4/err)"
fi

# ---- round-4: dedup first basic ----
case_start "dedup: keep first basic"
mkdir -p "$WORK/d1"
cat > "$WORK/d1/in.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,alice,5.00
1004,carol,1.00
1005,bob,99.00
CSV
cat > "$WORK/d1/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/d1/pipe.yaml" 2>"$WORK/d1/err"
EC=$?
EXP='{"order_id":"1001","customer":"alice","amount":"42.50"}
{"order_id":"1002","customer":"bob","amount":"17.00"}
{"order_id":"1004","customer":"carol","amount":"1.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d1/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d1/err"; then
  pass "dedup first basic"
else
  fail "dedup first basic" "exit=$EC got=$(cat $WORK/d1/out.jsonl 2>/dev/null) err=$(cat $WORK/d1/err)"
fi

# ---- round-4: dedup last ----
case_start "dedup: keep last"
mkdir -p "$WORK/d2"
cat > "$WORK/d2/in.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,alice,5.00
1004,carol,1.00
1005,bob,99.00
CSV
cat > "$WORK/d2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: last
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d2/pipe.yaml" 2>"$WORK/d2/err"
EC=$?
EXP='{"order_id":"1003","customer":"alice","amount":"5.00"}
{"order_id":"1004","customer":"carol","amount":"1.00"}
{"order_id":"1005","customer":"bob","amount":"99.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d2/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d2/err"; then
  pass "dedup last"
else
  fail "dedup last" "exit=$EC got=$(cat $WORK/d2/out.jsonl 2>/dev/null) err=$(cat $WORK/d2/err)"
fi

# ---- round-4: dedup multi-column ----
case_start "dedup: multi-column by"
mkdir -p "$WORK/d3"
cat > "$WORK/d3/in.csv" <<'CSV'
customer,region,amount
alice,US,1
alice,EU,2
alice,US,3
bob,US,4
alice,EU,5
CSV
cat > "$WORK/d3/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer, region]
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d3/pipe.yaml" 2>"$WORK/d3/err"
EC=$?
EXP='{"customer":"alice","region":"US","amount":"1"}
{"customer":"alice","region":"EU","amount":"2"}
{"customer":"bob","region":"US","amount":"4"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d3/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d3/err"; then
  pass "dedup multi-column"
else
  fail "dedup multi-column" "exit=$EC got=$(cat $WORK/d3/out.jsonl 2>/dev/null) err=$(cat $WORK/d3/err)"
fi

# ---- round-4: dedup missing by column aborts ----
case_start "dedup: missing by column aborts"
mkdir -p "$WORK/d4"
cat > "$WORK/d4/in.ndjson" <<'ND'
{"customer":"alice","amount":"1"}
{"amount":"2"}
ND
cat > "$WORK/d4/pipe.yaml" <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: dedup
    by: [customer]
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d4/pipe.yaml" 2>"$WORK/d4/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: dedup: ' "$WORK/d4/err"; then
  pass "dedup missing aborts"
else
  fail "dedup missing aborts" "exit=$EC err=$(cat $WORK/d4/err)"
fi

# ---- round-4: dedup empty by is config error ----
case_start "dedup: empty by config error"
mkdir -p "$WORK/d5"
cat > "$WORK/d5/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/d5/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d5/pipe.yaml" 2>"$WORK/d5/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*dedup' "$WORK/d5/err"; then
  pass "dedup empty by"
else
  fail "dedup empty by" "exit=$EC err=$(cat $WORK/d5/err)"
fi

# ---- round-4: dedup invalid keep is config error ----
case_start "dedup: invalid keep config error"
mkdir -p "$WORK/d6"
cat > "$WORK/d6/in.csv" <<'CSV'
a,b
1,2
CSV
cat > "$WORK/d6/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [a]
    keep: maybe
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d6/pipe.yaml" 2>"$WORK/d6/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:' "$WORK/d6/err"; then
  pass "dedup invalid keep"
else
  fail "dedup invalid keep" "exit=$EC err=$(cat $WORK/d6/err)"
fi

# ---- round-4: dedup + sort + limit composition ----
case_start "dedup + sort + limit"
mkdir -p "$WORK/d7"
cat > "$WORK/d7/in.csv" <<'CSV'
customer,amount
alice,10
bob,5
alice,20
carol,3
bob,15
CSV
cat > "$WORK/d7/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: last
  - type: sort
    keys:
      - column: amount
        as: number
        order: desc
  - type: limit
    count: 2
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d7/pipe.yaml" 2>"$WORK/d7/err"
EC=$?
# After dedup keep:last the surviving records (in order they appeared as
# "last" for each key) are:
#   alice last = 20, carol last = 3, bob last = 15
# Ingest order of survivors: carol(3), bob(15), alice(20) — per spec
# "emitted in the order those last records were seen".
# After sort desc by amount: alice(20), bob(15), carol(3).
# After limit 2: alice(20), bob(15).
EXP='{"customer":"alice","amount":"20"}
{"customer":"bob","amount":"15"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d7/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d7/err"; then
  pass "dedup+sort+limit"
else
  fail "dedup+sort+limit" "exit=$EC got=$(cat $WORK/d7/out.jsonl 2>/dev/null) err=$(cat $WORK/d7/err)"
fi

# ---- round-4: dedup default keep=first ----
case_start "dedup: default keep is first"
mkdir -p "$WORK/d8"
cat > "$WORK/d8/in.csv" <<'CSV'
k,v
a,1
a,2
b,3
a,4
CSV
cat > "$WORK/d8/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d8/pipe.yaml" 2>"$WORK/d8/err"
EC=$?
EXP='{"k":"a","v":"1"}
{"k":"b","v":"3"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d8/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d8/err"; then
  pass "dedup default first"
else
  fail "dedup default first" "exit=$EC got=$(cat $WORK/d8/out.jsonl 2>/dev/null) err=$(cat $WORK/d8/err)"
fi

# ---- round-4: dedup keep=min basic ----
case_start "dedup: keep min basic"
mkdir -p "$WORK/d9"
cat > "$WORK/d9/in.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,alice,5.00
1004,carol,1.00
1005,bob,99.00
CSV
cat > "$WORK/d9/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: min
    on: amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d9/pipe.yaml" 2>"$WORK/d9/err"
EC=$?
# alice min = 5.00 (1003); bob min = 17.00 (1002); carol = 1.00 (1004).
# Input-relative order of survivors: 1002, 1003, 1004.
EXP='{"order_id":"1002","customer":"bob","amount":"17.00"}
{"order_id":"1003","customer":"alice","amount":"5.00"}
{"order_id":"1004","customer":"carol","amount":"1.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d9/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d9/err"; then
  pass "dedup min basic"
else
  fail "dedup min basic" "exit=$EC got=$(cat $WORK/d9/out.jsonl 2>/dev/null) err=$(cat $WORK/d9/err)"
fi

# ---- round-4: dedup keep=max basic ----
case_start "dedup: keep max basic"
mkdir -p "$WORK/d10"
cat > "$WORK/d10/in.csv" <<'CSV'
order_id,customer,amount
1001,alice,42.50
1002,bob,17.00
1003,alice,5.00
1004,carol,1.00
1005,bob,99.00
CSV
cat > "$WORK/d10/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: max
    on: amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d10/pipe.yaml" 2>"$WORK/d10/err"
EC=$?
# alice max = 42.50 (1001); bob max = 99.00 (1005); carol = 1.00 (1004).
# Input order of survivors: 1001, 1004, 1005.
EXP='{"order_id":"1001","customer":"alice","amount":"42.50"}
{"order_id":"1004","customer":"carol","amount":"1.00"}
{"order_id":"1005","customer":"bob","amount":"99.00"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d10/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d10/err"; then
  pass "dedup max basic"
else
  fail "dedup max basic" "exit=$EC got=$(cat $WORK/d10/out.jsonl 2>/dev/null) err=$(cat $WORK/d10/err)"
fi

# ---- round-4: dedup min with sentinels; finite always beats sentinel ----
case_start "dedup: min finite beats sentinel"
mkdir -p "$WORK/d11"
cat > "$WORK/d11/in.ndjson" <<'ND'
{"user":"alice","duration":""}
{"user":"alice","duration":"3.0"}
{"user":"alice"}
{"user":"bob","duration":""}
{"user":"bob"}
ND
cat > "$WORK/d11/pipe.yaml" <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: dedup
    by: [user]
    keep: min
    on: duration
    fallback: first
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d11/pipe.yaml" 2>"$WORK/d11/err"
EC=$?
# alice has one finite (3.0) -> alice survivor is the finite record.
# bob has only sentinels -> fallback:first -> the first bob row (empty duration).
# Input order of survivors: alice(3.0) @idx1, bob(empty) @idx3.
EXP='{"user":"alice","duration":"3.0"}
{"user":"bob","duration":""}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d11/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d11/err"; then
  pass "dedup min finite beats sentinel"
else
  fail "dedup min finite beats sentinel" "exit=$EC got=$(cat $WORK/d11/out.jsonl 2>/dev/null) err=$(cat $WORK/d11/err)"
fi

# ---- round-4: dedup min tie -> fallback last ----
case_start "dedup: min tie with fallback last"
mkdir -p "$WORK/d12"
cat > "$WORK/d12/in.csv" <<'CSV'
k,v
a,5
a,5
a,7
b,3
b,3
CSV
cat > "$WORK/d12/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    keep: min
    on: v
    fallback: last
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d12/pipe.yaml" 2>"$WORK/d12/err"
EC=$?
# a: finite values 5,5,7; min = 5; tie between row 0 and row 1; fallback:last -> row 1.
# b: finite values 3,3; min = 3; tie between row 3 and row 4; fallback:last -> row 4.
# Input order of survivors: idx 1 (a,5), idx 4 (b,3).
EXP='{"k":"a","v":"5"}
{"k":"b","v":"3"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d12/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d12/err"; then
  pass "dedup min tie fallback last"
else
  fail "dedup min tie fallback last" "exit=$EC got=$(cat $WORK/d12/out.jsonl 2>/dev/null) err=$(cat $WORK/d12/err)"
fi

# ---- round-4: dedup min on non-numeric -> hard error ----
case_start "dedup: min non-numeric on aborts"
mkdir -p "$WORK/d13"
cat > "$WORK/d13/in.csv" <<'CSV'
k,v
a,5
a,oops
CSV
cat > "$WORK/d13/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    keep: min
    on: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d13/pipe.yaml" 2>"$WORK/d13/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: dedup: ' "$WORK/d13/err"; then
  pass "dedup min non-numeric aborts"
else
  fail "dedup min non-numeric aborts" "exit=$EC err=$(cat $WORK/d13/err)"
fi

# ---- round-4: dedup keep=min without on is config error ----
case_start "dedup: min requires on (config error)"
mkdir -p "$WORK/d14"
cat > "$WORK/d14/in.csv" <<'CSV'
k,v
a,1
CSV
cat > "$WORK/d14/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    keep: min
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d14/pipe.yaml" 2>"$WORK/d14/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*dedup' "$WORK/d14/err"; then
  pass "dedup min no on config err"
else
  fail "dedup min no on config err" "exit=$EC err=$(cat $WORK/d14/err)"
fi

# ---- round-4: dedup keep=first WITH on is config error ----
case_start "dedup: first with on (config error)"
mkdir -p "$WORK/d15"
cat > "$WORK/d15/in.csv" <<'CSV'
k,v
a,1
CSV
cat > "$WORK/d15/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    keep: first
    on: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d15/pipe.yaml" 2>"$WORK/d15/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*dedup' "$WORK/d15/err"; then
  pass "dedup first with on config err"
else
  fail "dedup first with on config err" "exit=$EC err=$(cat $WORK/d15/err)"
fi

# ---- round-4: dedup empty by-value forms its own group (unlike join) ----
case_start "dedup: empty by-value is own group"
mkdir -p "$WORK/d16"
cat > "$WORK/d16/in.csv" <<'CSV'
k,v
,1
,2
a,3
a,4
CSV
cat > "$WORK/d16/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d16/pipe.yaml" 2>"$WORK/d16/err"
EC=$?
# Two groups: "" and "a". keep=first by default -> first row of each group.
EXP='{"k":"","v":"1"}
{"k":"a","v":"3"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d16/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=4 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d16/err"; then
  pass "dedup empty by-value group"
else
  fail "dedup empty by-value group" "exit=$EC got=$(cat $WORK/d16/out.jsonl 2>/dev/null) err=$(cat $WORK/d16/err)"
fi

# ---- round-4: dedup max with all-sentinel group + fallback default first ----
case_start "dedup: max all-sentinel fallback default first"
mkdir -p "$WORK/d17"
cat > "$WORK/d17/in.ndjson" <<'ND'
{"k":"a","v":"10"}
{"k":"a"}
{"k":"b"}
{"k":"b","v":""}
{"k":"b"}
ND
cat > "$WORK/d17/pipe.yaml" <<'YAML'
input:
  path: in.ndjson
  format: ndjson
stages:
  - type: dedup
    by: [k]
    keep: max
    on: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d17/pipe.yaml" 2>"$WORK/d17/err"
EC=$?
# a: finite 10 + sentinel -> finite wins -> idx 0.
# b: all sentinel -> fallback default=first -> idx 2 (first b row).
# Input order of survivors: idx 0 (a,10), idx 2 (b absent).
EXP='{"k":"a","v":"10"}
{"k":"b"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/d17/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/d17/err"; then
  pass "dedup max all-sentinel"
else
  fail "dedup max all-sentinel" "exit=$EC got=$(cat $WORK/d17/out.jsonl 2>/dev/null) err=$(cat $WORK/d17/err)"
fi

# ---- round-4: dedup invalid fallback config error ----
case_start "dedup: invalid fallback config error"
mkdir -p "$WORK/d18"
cat > "$WORK/d18/in.csv" <<'CSV'
k,v
a,1
CSV
cat > "$WORK/d18/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    keep: min
    on: v
    fallback: middle
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/d18/pipe.yaml" 2>"$WORK/d18/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*dedup' "$WORK/d18/err"; then
  pass "dedup invalid fallback"
else
  fail "dedup invalid fallback" "exit=$EC err=$(cat $WORK/d18/err)"
fi

# ---- dedup: when predicate basic pass-through ----
case_start "dedup: when predicate subsets participants"
mkdir -p "$WORK/w1"
cat > "$WORK/w1/in.csv" <<'CSV'
id,customer,status,amount
1,alice,open,10
2,alice,closed,20
3,alice,open,30
4,bob,closed,40
5,bob,open,50
6,bob,open,60
CSV
cat > "$WORK/w1/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: first
    when:
      column: status
      op: "=="
      value: open
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/w1/pipe.yaml" 2>"$WORK/w1/err"
EC=$?
# Participants (status==open): id 1 (alice,open), 3 (alice,open), 5 (bob,open), 6 (bob,open).
# keep first per customer among participants: alice→id1, bob→id5.
# Pass-through (status!=open): id 2 (closed), 4 (closed).
# Output order interleaves in ingest position: 1 (survivor), 2 (pass-through), 4 (pass-through), 5 (survivor).
EXPECTED='{"id":"1","customer":"alice","status":"open","amount":"10"}
{"id":"2","customer":"alice","status":"closed","amount":"20"}
{"id":"4","customer":"bob","status":"closed","amount":"40"}
{"id":"5","customer":"bob","status":"open","amount":"50"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/w1/out.jsonl")" = "$EXPECTED" ] && grep -qE '^flowctl: processed=6 emitted=4 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/w1/err"; then
  pass "dedup when == subsets participants"
else
  fail "dedup when == subsets participants" "exit=$EC out=$(cat $WORK/w1/out.jsonl) err=$(cat $WORK/w1/err)"
fi

# ---- dedup: when with keep=min ----
case_start "dedup: when with keep=min"
mkdir -p "$WORK/w2"
cat > "$WORK/w2/in.csv" <<'CSV'
id,customer,status,amount
1,alice,open,30
2,alice,closed,5
3,alice,open,20
4,bob,open,50
5,bob,open,10
CSV
cat > "$WORK/w2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: min
    on: amount
    when:
      column: status
      op: "=="
      value: open
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/w2/pipe.yaml" 2>"$WORK/w2/err"
EC=$?
# Participants: id 1,3 (alice), 4,5 (bob). Pass-through: id 2.
# alice min amount 20 → id 3. bob min amount 10 → id 5.
# Order: id 2 at position 2 (pass-through), id 3 at 3 (survivor), id 5 at 5 (survivor).
EXPECTED='{"id":"2","customer":"alice","status":"closed","amount":"5"}
{"id":"3","customer":"alice","status":"open","amount":"20"}
{"id":"5","customer":"bob","status":"open","amount":"10"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/w2/out.jsonl")" = "$EXPECTED" ]; then
  pass "dedup when with keep=min"
else
  fail "dedup when with keep=min" "exit=$EC out=$(cat $WORK/w2/out.jsonl) err=$(cat $WORK/w2/err)"
fi

# ---- dedup: when numeric op with non-numeric value passes through ----
case_start "dedup: when numeric op non-numeric passes through"
mkdir -p "$WORK/w3"
cat > "$WORK/w3/in.csv" <<'CSV'
id,customer,score
1,alice,10
2,alice,5
3,alice,abc
4,bob,8
CSV
cat > "$WORK/w3/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [customer]
    keep: first
    when:
      column: score
      op: ">"
      value: "0"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/w3/pipe.yaml" 2>"$WORK/w3/err"
EC=$?
# Participants: id 1 (10>0), 2 (5>0), 4 (8>0). id 3 (abc non-numeric) passes through unchanged, no counter increment.
# alice survivor = id 1, bob survivor = id 4.
# Output: id 1 (survivor), id 3 (pass-through at pos 3), id 4 (survivor).
EXPECTED='{"id":"1","customer":"alice","score":"10"}
{"id":"3","customer":"alice","score":"abc"}
{"id":"4","customer":"bob","score":"8"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/w3/out.jsonl")" = "$EXPECTED" ] && grep -qE '^flowctl: processed=4 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/w3/err"; then
  pass "dedup when numeric non-numeric passes through"
else
  fail "dedup when numeric non-numeric passes through" "exit=$EC out=$(cat $WORK/w3/out.jsonl) err=$(cat $WORK/w3/err)"
fi

# ---- dedup: when column missing passes through (ndjson) ----
case_start "dedup: when column missing passes through"
mkdir -p "$WORK/w4"
cat > "$WORK/w4/in.jsonl" <<'JSONL'
{"id":"1","customer":"alice","status":"open"}
{"id":"2","customer":"alice"}
{"id":"3","customer":"alice","status":"open"}
{"id":"4","customer":"bob","status":"open"}
JSONL
cat > "$WORK/w4/pipe.yaml" <<'YAML'
input:
  path: in.jsonl
  format: ndjson
stages:
  - type: dedup
    by: [customer]
    keep: first
    when:
      column: status
      op: "=="
      value: open
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/w4/pipe.yaml" 2>"$WORK/w4/err"
EC=$?
# id 2 missing status → does NOT match == (missing is not a match) → passes through.
# Participants: id 1, 3, 4. alice survivor = id 1, bob survivor = id 4.
# Output: id 1 (survivor), id 2 (pass-through), id 4 (survivor). id 3 is dropped (participant but not first).
EXPECTED='{"id":"1","customer":"alice","status":"open"}
{"id":"2","customer":"alice"}
{"id":"4","customer":"bob","status":"open"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/w4/out.jsonl")" = "$EXPECTED" ]; then
  pass "dedup when column missing passes through"
else
  fail "dedup when column missing passes through" "exit=$EC out=$(cat $WORK/w4/out.jsonl) err=$(cat $WORK/w4/err)"
fi

# ---- dedup: keep unique basic ----
case_start "dedup: keep unique drops groups with size>=2"
mkdir -p "$WORK/u1"
cat > "$WORK/u1/in.csv" <<'CSV'
id,customer
1,alice
2,bob
3,alice
4,carol
5,bob
6,dave
CSV
cat > "$WORK/u1/pipe.yaml" <<'YAML'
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
/app/flowctl run --config "$WORK/u1/pipe.yaml" 2>"$WORK/u1/err"
EC=$?
# alice(size 2) and bob(size 2) drop entirely; carol & dave survive (size 1 each).
EXPECTED='{"id":"4","customer":"carol"}
{"id":"6","customer":"dave"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/u1/out.jsonl")" = "$EXPECTED" ] && grep -qE '^flowctl: processed=6 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/u1/err"; then
  pass "dedup unique basic"
else
  fail "dedup unique basic" "exit=$EC out=$(cat $WORK/u1/out.jsonl) err=$(cat $WORK/u1/err)"
fi

# ---- dedup: unique with on is config error ----
case_start "dedup: unique with on is config error"
mkdir -p "$WORK/u2"
cat > "$WORK/u2/in.csv" <<'CSV'
k,v
a,1
CSV
cat > "$WORK/u2/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    keep: unique
    on: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/u2/pipe.yaml" 2>"$WORK/u2/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*dedup' "$WORK/u2/err"; then
  pass "dedup unique with on config err"
else
  fail "dedup unique with on config err" "exit=$EC err=$(cat $WORK/u2/err)"
fi

# ---- dedup: unique with when ----
case_start "dedup: unique combined with when predicate"
mkdir -p "$WORK/u3"
cat > "$WORK/u3/in.csv" <<'CSV'
id,tag,status
1,x,active
2,y,inactive
3,x,active
4,z,active
5,y,active
6,z,inactive
CSV
cat > "$WORK/u3/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [tag]
    keep: unique
    when:
      column: status
      op: "=="
      value: active
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/u3/pipe.yaml" 2>"$WORK/u3/err"
EC=$?
# Participants (status==active): id 1(x), 3(x), 4(z), 5(y).
# Groups among participants: x→{1,3}(size 2 drop), z→{4}(size 1 survive), y→{5}(size 1 survive).
# Pass-through (status!=active): id 2(y), 6(z) — emitted at original positions unchanged.
# Output order (input positions): 2 (pass), 4 (survivor), 5 (survivor), 6 (pass).
EXPECTED='{"id":"2","tag":"y","status":"inactive"}
{"id":"4","tag":"z","status":"active"}
{"id":"5","tag":"y","status":"active"}
{"id":"6","tag":"z","status":"inactive"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/u3/out.jsonl")" = "$EXPECTED" ]; then
  pass "dedup unique with when"
else
  fail "dedup unique with when" "exit=$EC out=$(cat $WORK/u3/out.jsonl) err=$(cat $WORK/u3/err)"
fi

# ---- dedup: unique with multi-column by ----
case_start "dedup: unique with multi-column by"
mkdir -p "$WORK/u4"
cat > "$WORK/u4/in.csv" <<'CSV'
id,region,customer
1,NA,alice
2,NA,alice
3,EU,alice
4,NA,bob
CSV
cat > "$WORK/u4/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [region, customer]
    keep: unique
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/u4/pipe.yaml" 2>"$WORK/u4/err"
EC=$?
# (NA,alice) group = {1,2} size 2 → drop. (EU,alice) = {3} size 1 → survive. (NA,bob) = {4} size 1 → survive.
EXPECTED='{"id":"3","region":"EU","customer":"alice"}
{"id":"4","region":"NA","customer":"bob"}'
if [ "$EC" = "0" ] && [ "$(cat "$WORK/u4/out.jsonl")" = "$EXPECTED" ]; then
  pass "dedup unique multi-column"
else
  fail "dedup unique multi-column" "exit=$EC out=$(cat $WORK/u4/out.jsonl) err=$(cat $WORK/u4/err)"
fi

# ---- dedup: when with invalid op is config error ----
case_start "dedup: when invalid op is config error"
mkdir -p "$WORK/w5"
cat > "$WORK/w5/in.csv" <<'CSV'
k,v
a,1
CSV
cat > "$WORK/w5/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: dedup
    by: [k]
    when:
      column: v
      op: "~="
      value: "1"
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/w5/pipe.yaml" 2>"$WORK/w5/err"
EC=$?
if [ "$EC" != "0" ] && grep -Eq '^flowctl: config:.*dedup' "$WORK/w5/err"; then
  pass "dedup when invalid op"
else
  fail "dedup when invalid op" "exit=$EC err=$(cat $WORK/w5/err)"
fi

# ---- final summary ----
echo ""
echo "===================="
echo "Total: $TOTAL  Passed: $PASSED  Failed: $((TOTAL - PASSED))"
if [ -n "$FAILED_CASES" ]; then
  echo -e "Failed cases:$FAILED_CASES"
fi

if [ "$PASSED" = "$TOTAL" ]; then
  echo 1 > /logs/verifier/reward.txt
else
  echo 0 > /logs/verifier/reward.txt
fi
