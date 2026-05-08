#!/bin/bash
# Round 2 cumulative test. Verifies that round-1 behaviours still work AND
# the new SQLite input and group stage behave per instruction.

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

# ---- regression: filter+sort+project still works (round-1 sample) ----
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

# ---- new: sqlite happy path (integer + real + text + null) ----
case_start "sqlite simple SELECT"
mkdir -p "$WORK/s"
sqlite3 "$WORK/s/db.sqlite" <<'SQL'
CREATE TABLE items (id INTEGER, name TEXT, price REAL, note TEXT);
INSERT INTO items VALUES (1, 'apple', 1.5, NULL);
INSERT INTO items VALUES (2, 'banana', 3.0, 'fresh');
INSERT INTO items VALUES (-3, 'carrot', 2.25, 'bulk');
SQL
cat > "$WORK/s/pipe.yaml" <<'YAML'
input:
  path: db.sqlite
  format: sqlite
  query: "SELECT id, name, price, note FROM items ORDER BY id DESC"
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/s/pipe.yaml" 2>"$WORK/s/err"
EC=$?
# Expected order: id=2, id=1, id=-3 (ORDER BY id DESC)
EXP='{"id":"2","name":"banana","price":"3","note":"fresh"}
{"id":"1","name":"apple","price":"1.5","note":""}
{"id":"-3","name":"carrot","price":"2.25","note":"bulk"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/s/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=3 emitted=3 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/s/err"; then
  pass "sqlite simple SELECT"
else
  fail "sqlite simple SELECT" "exit=$EC got=$(cat $WORK/s/out.jsonl 2>/dev/null) err=$(cat $WORK/s/err)"
fi

# ---- new: sqlite missing query is config error ----
case_start "sqlite missing query"
mkdir -p "$WORK/sq"
sqlite3 "$WORK/sq/db.sqlite" "CREATE TABLE t(x);"
cat > "$WORK/sq/pipe.yaml" <<'YAML'
input:
  path: db.sqlite
  format: sqlite
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/sq/pipe.yaml" 2>"$WORK/sq/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: config:' "$WORK/sq/err"; then
  pass "sqlite missing query"
else
  fail "sqlite missing query" "exit=$EC err=$(cat $WORK/sq/err)"
fi

# ---- new: sqlite missing file is input error ----
case_start "sqlite missing file"
mkdir -p "$WORK/sm"
cat > "$WORK/sm/pipe.yaml" <<'YAML'
input:
  path: nope.db
  format: sqlite
  query: "SELECT 1"
stages: []
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/sm/pipe.yaml" 2>"$WORK/sm/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: input:' "$WORK/sm/err"; then
  pass "sqlite missing file"
else
  fail "sqlite missing file" "exit=$EC err=$(cat $WORK/sm/err)"
fi

# ---- new: group by single column with count+sum+avg ----
case_start "group count+sum+avg"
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
# first-seen order: paid then pending
EXP='{"status":"paid","n":"3","total":"60","avg_amount":"20"}
{"status":"pending","n":"2","total":"20","avg_amount":"10"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/g/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/g/err"; then
  pass "group count+sum+avg"
else
  fail "group count+sum+avg" "exit=$EC got=$(cat $WORK/g/out.jsonl 2>/dev/null) err=$(cat $WORK/g/err)"
fi

# ---- new: group min+max ----
case_start "group min+max"
mkdir -p "$WORK/gm"
cat > "$WORK/gm/in.csv" <<'CSV'
id,group,v
1,a,3
2,a,1
3,a,2
4,b,7
5,b,7
CSV
cat > "$WORK/gm/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [group]
    aggregates:
      - as: lo
        op: min
        column: v
      - as: hi
        op: max
        column: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/gm/pipe.yaml" 2>"$WORK/gm/err"
EC=$?
EXP='{"group":"a","lo":"1","hi":"3"}
{"group":"b","lo":"7","hi":"7"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/gm/out.jsonl)" = "$EXP" ]; then
  pass "group min+max"
else
  fail "group min+max" "exit=$EC got=$(cat $WORK/gm/out.jsonl 2>/dev/null)"
fi

# ---- new: multi-column group by ----
case_start "group multi-by"
mkdir -p "$WORK/gmb"
cat > "$WORK/gmb/in.csv" <<'CSV'
id,region,product,amount
1,west,apple,10
2,east,apple,20
3,west,apple,5
4,west,banana,8
5,east,banana,3
CSV
cat > "$WORK/gmb/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [region, product]
    aggregates:
      - as: total
        op: sum
        column: amount
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/gmb/pipe.yaml" 2>"$WORK/gmb/err"
EC=$?
# first-seen groups: (west,apple), (east,apple), (west,banana), (east,banana)
EXP='{"region":"west","product":"apple","total":"15"}
{"region":"east","product":"apple","total":"20"}
{"region":"west","product":"banana","total":"8"}
{"region":"east","product":"banana","total":"3"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/gmb/out.jsonl)" = "$EXP" ]; then
  pass "group multi-by"
else
  fail "group multi-by" "exit=$EC got=$(cat $WORK/gmb/out.jsonl 2>/dev/null)"
fi

# ---- new: group + downstream sort + limit ----
case_start "group then sort then limit"
mkdir -p "$WORK/gsl"
cat > "$WORK/gsl/in.csv" <<'CSV'
id,cat,v
1,a,5
2,b,10
3,c,3
4,a,7
5,b,1
6,d,99
CSV
cat > "$WORK/gsl/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [cat]
    aggregates:
      - as: total
        op: sum
        column: v
  - type: sort
    keys:
      - column: total
        order: desc
        as: number
  - type: limit
    count: 2
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/gsl/pipe.yaml" 2>"$WORK/gsl/err"
EC=$?
# per-group totals: a=12, b=11, c=3, d=99  -> top 2 desc: d, a
EXP='{"cat":"d","total":"99"}
{"cat":"a","total":"12"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/gsl/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=6 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/gsl/err"; then
  pass "group then sort then limit"
else
  fail "group then sort then limit" "exit=$EC got=$(cat $WORK/gsl/out.jsonl 2>/dev/null) err=$(cat $WORK/gsl/err)"
fi

# ---- new: group non-numeric aggregate value aborts ----
case_start "group non-numeric aborts"
mkdir -p "$WORK/gn"
cat > "$WORK/gn/in.csv" <<'CSV'
id,cat,v
1,a,5
2,a,NA
CSV
cat > "$WORK/gn/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [cat]
    aggregates:
      - as: total
        op: sum
        column: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/gn/pipe.yaml" 2>"$WORK/gn/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: group:' "$WORK/gn/err"; then
  pass "group non-numeric aborts"
else
  fail "group non-numeric aborts" "exit=$EC err=$(cat $WORK/gn/err)"
fi

# ---- new: group missing by column aborts ----
case_start "group missing by column"
mkdir -p "$WORK/gmi"
cat > "$WORK/gmi/in.csv" <<'CSV'
id,v
1,5
CSV
cat > "$WORK/gmi/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [missing]
    aggregates:
      - as: n
        op: count
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/gmi/pipe.yaml" 2>"$WORK/gmi/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: group:' "$WORK/gmi/err"; then
  pass "group missing by column"
else
  fail "group missing by column" "exit=$EC err=$(cat $WORK/gmi/err)"
fi

# ---- new: config error — empty group.by ----
case_start "group empty by is config error"
mkdir -p "$WORK/ge"
cat > "$WORK/ge/in.csv" <<'CSV'
id
1
CSV
cat > "$WORK/ge/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: []
    aggregates:
      - as: n
        op: count
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/ge/pipe.yaml" 2>"$WORK/ge/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: config:' "$WORK/ge/err"; then
  pass "group empty by"
else
  fail "group empty by" "exit=$EC err=$(cat $WORK/ge/err)"
fi

# ---- new: config error — duplicate aggregate 'as' ----
case_start "group duplicate as is config error"
mkdir -p "$WORK/gd"
cat > "$WORK/gd/in.csv" <<'CSV'
id,v
1,5
CSV
cat > "$WORK/gd/pipe.yaml" <<'YAML'
input:
  path: in.csv
  format: csv
stages:
  - type: group
    by: [id]
    aggregates:
      - as: x
        op: count
      - as: x
        op: sum
        column: v
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/gd/pipe.yaml" 2>"$WORK/gd/err"
EC=$?
if [ "$EC" != "0" ] && grep -q '^flowctl: config:' "$WORK/gd/err"; then
  pass "group duplicate as"
else
  fail "group duplicate as" "exit=$EC err=$(cat $WORK/gd/err)"
fi

# ---- new: sqlite + group full pipeline (instruction sample) ----
case_start "sqlite + group full example"
mkdir -p "$WORK/full"
sqlite3 "$WORK/full/orders.db" <<'SQL'
CREATE TABLE orders (order_id INTEGER, customer TEXT, amount REAL, currency TEXT, status TEXT);
INSERT INTO orders VALUES (1001, 'alice', 42.50, 'USD', 'paid');
INSERT INTO orders VALUES (1002, 'bob',   17.00, 'USD', 'pending');
INSERT INTO orders VALUES (1003, 'carol', 120.00, 'EUR', 'paid');
INSERT INTO orders VALUES (1004, 'dave',  5.00, 'USD', 'paid');
INSERT INTO orders VALUES (1005, 'eve',   9.00, 'EUR', 'pending');
SQL
cat > "$WORK/full/pipe.yaml" <<'YAML'
input:
  path: orders.db
  format: sqlite
  query: "SELECT order_id, customer, amount, currency, status FROM orders ORDER BY order_id"
stages:
  - type: filter
    where:
      column: status
      op: "=="
      value: paid
  - type: group
    by: [currency]
    aggregates:
      - as: n
        op: count
      - as: total
        op: sum
        column: amount
      - as: avg_amount
        op: avg
        column: amount
  - type: sort
    keys:
      - column: total
        order: desc
        as: number
output:
  path: out.jsonl
  format: jsonl
YAML
/app/flowctl run --config "$WORK/full/pipe.yaml" 2>"$WORK/full/err"
EC=$?
# paid rows: (1001,USD,42.5) (1003,EUR,120) (1004,USD,5)
# groups by currency (first seen: USD, then EUR): USD=[42.5,5]=47.5, EUR=[120]=120
# sort by total desc: EUR=120, USD=47.5
EXP='{"currency":"EUR","n":"1","total":"120","avg_amount":"120"}
{"currency":"USD","n":"2","total":"47.5","avg_amount":"23.75"}'
if [ "$EC" = "0" ] && [ "$(cat $WORK/full/out.jsonl)" = "$EXP" ] \
  && grep -q '^flowctl: processed=5 emitted=2 dropped_nonnumeric=0 dropped_missing=0$' "$WORK/full/err"; then
  pass "sqlite + group full example"
else
  fail "sqlite + group full example" "exit=$EC got=$(cat $WORK/full/out.jsonl 2>/dev/null) err=$(cat $WORK/full/err)"
fi

# ---- final reward ----
echo ""
echo "=============================="
echo "Round 2: $PASSED / $TOTAL cases passed"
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
