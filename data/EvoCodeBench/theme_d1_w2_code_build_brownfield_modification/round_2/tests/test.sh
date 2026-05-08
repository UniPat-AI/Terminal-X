#!/bin/bash
cd /app
TOTAL=0
PASSED=0

check_file() {
    local name=$1
    local file=$2
    local expected_file=$3
    TOTAL=$((TOTAL + 1))
    actual=$(timeout 10 ./minicc "$file" 2>/dev/null)
    expected=$(cat "$expected_file")
    if [ "$actual" = "$expected" ]; then
        echo "PASS: $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL: $name"
        echo "  expected: $expected"
        echo "  actual:   $actual"
    fi
}

check() {
    local name=$1
    local program=$2
    local expected=$3
    TOTAL=$((TOTAL + 1))
    actual=$(echo "$program" | timeout 10 ./minicc /dev/stdin 2>/dev/null)
    if [ "$actual" = "$expected" ]; then
        echo "PASS: $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL: $name"
        echo "  expected: $expected"
        echo "  actual:   $actual"
    fi
}

check_fail() {
    local name=$1
    local program=$2
    TOTAL=$((TOTAL + 1))
    echo "$program" | timeout 10 ./minicc /dev/stdin > /tmp/minicc-fail-check.out 2>/dev/null
    status=$?
    if [ "$status" -ne 0 ] && [ "$status" -ne 124 ]; then
        echo "PASS: $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL: $name"
        echo "  expected: program should fail"
        echo "  actual:   exit status $status"
    fi
}

###############################################################################
# Section 1: Existing tests (from Round 1 - must still pass)
###############################################################################
check_file "basic_arith" "tests/programs/basic_arith.mini" "tests/expected/basic_arith.expected"
check_file "variables" "tests/programs/variables.mini" "tests/expected/variables.expected"
check_file "if_else" "tests/programs/if_else.mini" "tests/expected/if_else.expected"
check_file "while_loop" "tests/programs/while_loop.mini" "tests/expected/while_loop.expected"
check_file "functions" "tests/programs/functions.mini" "tests/expected/functions.expected"
check_file "todo_strings" "tests/programs/todo_strings.mini" "tests/expected/todo_strings.expected"
check_file "todo_precedence" "tests/programs/todo_precedence.mini" "tests/expected/todo_precedence.expected"
check_file "todo_nested_calls" "tests/programs/todo_nested_calls.mini" "tests/expected/todo_nested_calls.expected"
check_file "todo_complex" "tests/programs/todo_complex.mini" "tests/expected/todo_complex.expected"

###############################################################################
# Section 2: Round 1 features (still must pass)
###############################################################################
check "for loop basic sum" '
let sum = 0;
for (let i = 1; i <= 10; i += 1) {
    sum += i;
}
print sum;
' "55"

check "break in for loop" '
let sum = 0;
for (let i = 1; i <= 10; i += 1) {
    if (i > 3) { break; }
    sum += i;
}
print sum;
' "6"

check "for..in basic" '
let arr = [10, 20, 30, 40, 50];
let sum = 0;
for (x in arr) { sum += x; }
print sum;
' "150"

check "compound assignment" '
let a = 10;
a += 5;
print a;
a *= 3;
print a;
' "15
45"

check "compound assignment on globals" '
counter = 1;
fn bump() {
    counter += 4;
}
bump();
print counter;
' "5"

check "continue in for loop" '
let sum = 0;
for (let i = 0; i < 10; i += 1) {
    if (i % 2 == 0) { continue; }
    sum += i;
}
print sum;
' "25"

check_fail "for loop initializer let is scoped to loop" '
for (let i = 0; i < 2; i += 1) {
    print i;
}
print i;
'

check_fail "for..in binding is scoped to loop body" '
let arr = [1, 2, 3];
for (x in arr) {
    print x;
}
print x;
'

check_fail "non-add compound assignment rejects strings" '
let s = "ab";
s *= 2;
'

###############################################################################
# Section 3: Short-circuit && (correction)
###############################################################################
check "short-circuit AND skips side effect" '
fn side() { print "bad"; return 1; }
let x = 0 && side();
print x;
' "0"

check "short-circuit AND evaluates right when left truthy" '
fn side() { print "ok"; return 42; }
let x = 1 && side();
print x;
' "ok
42"

check "short-circuit AND returns left value if falsy" '
let x = 0 && 99;
print x;
' "0"

check "short-circuit AND returns right value if left truthy" '
let x = 1 && 42;
print x;
let y = "hello" && 99;
print y;
' "42
99"

check "short-circuit OR skips side effect" '
fn side() { print "bad"; return 1; }
let x = 1 || side();
print x;
' "1"

check "short-circuit OR evaluates right when left falsy" '
fn side() { print "ok"; return 77; }
let x = 0 || side();
print x;
' "ok
77"

check "short-circuit OR returns left value if truthy" '
let x = 42 || 0;
print x;
let y = "hi" || 0;
print y;
' "42
hi"

check "short-circuit OR returns right value if left falsy" '
let x = 0 || 99;
print x;
' "99"

check "short-circuit with index guard" '
let arr = [10, 20, 30];
let i = 5;
if (i < len(arr) && arr[i] > 0) {
    print "unreachable";
}
print "safe";
let j = 1;
if (j < len(arr) && arr[j] > 10) {
    print "found";
}
' "safe
found"

###############################################################################
# Section 4: len() builtin
###############################################################################
check "len of array" '
let arr = [1, 2, 3, 4, 5];
print len(arr);
let empty = [];
print len(empty);
' "5
0"

check "len of string" '
let s = "hello";
print len(s);
let empty = "";
print len(empty);
' "5
0"

###############################################################################
# Section 5: Closures - basic
###############################################################################
check "basic closure creation and call" '
let double = fn(x) { return x * 2; };
print double(3);
print double(10);
' "6
20"

check "closure with multiple params" '
let add = fn(a, b) { return a + b; };
print add(3, 4);
print add(10, 20);
' "7
30"

check "closure captures enclosing variable" '
let factor = 5;
let mul = fn(x) { return x * factor; };
print mul(3);
print mul(7);
' "15
35"

check "closure capture is by value (snapshot)" '
let n = 10;
let get_n = fn() { return n; };
n = 20;
print get_n();
print n;
' "10
20"

###############################################################################
# Section 6: Closures - higher-order
###############################################################################
check "closure passed as argument" '
fn apply(f, x) { return f(x); }
let inc = fn(n) { return n + 1; };
print apply(inc, 5);
print apply(inc, 99);
' "6
100"

check "closure returned from function" '
fn make_adder(n) {
    return fn(x) { return x + n; };
}
let add5 = make_adder(5);
let add10 = make_adder(10);
print add5(3);
print add10(3);
' "8
13"

check "closure factory with different captures" '
fn make_multiplier(factor) {
    return fn(x) { return x * factor; };
}
let times2 = make_multiplier(2);
let times3 = make_multiplier(3);
print times2(7);
print times3(7);
' "14
21"

check "closures created in same scope capture independent values" '
fn make_counter(start) {
    let count = start;
    let get = fn() { return count; };
    let inc = fn() { count = count + 1; return count; };
    return [get, inc];
}
let pair = make_counter(10);
let get = pair[0];
let inc = pair[1];
print get();
print inc();
print get();
' "10
11
10"

check "nested closure calls" '
fn compose(f, g) {
    return fn(x) { return f(g(x)); };
}
let double = fn(x) { return x * 2; };
let inc = fn(x) { return x + 1; };
let double_then_inc = compose(inc, double);
print double_then_inc(5);
' "11"

###############################################################################
# Section 7: Closures + other features combined
###############################################################################
check "closure with short-circuit" '
let zero_fn = fn() { return 0; };
let val_fn = fn() { return 42; };
let x = zero_fn() || val_fn();
print x;
let y = val_fn() && zero_fn();
print y;
' "42
0"

check "array of closures" '
fn make_adder(n) {
    return fn(x) { return x + n; };
}
let fns = [make_adder(1), make_adder(2), make_adder(3)];
let sum = 0;
for (f in fns) {
    sum += f(10);
}
print sum;
' "36"

check "closure with len and short-circuit" '
fn safe_get(arr, i) {
    if (i < len(arr) && i >= 0) {
        return arr[i];
    }
    return -1;
}
let data = [100, 200, 300];
print safe_get(data, 1);
print safe_get(data, 5);
print safe_get(data, 0);
' "200
-1
100"

check "higher-order map pattern" '
fn map_sum(arr, f) {
    let total = 0;
    for (x in arr) {
        total += f(x);
    }
    return total;
}
let nums = [1, 2, 3, 4, 5];
let sq = fn(x) { return x * x; };
print map_sum(nums, sq);
' "55"

###############################################################################
# Section 8: Array mutation - index assignment
###############################################################################
check "basic index assignment" '
let arr = [1, 2, 3];
arr[0] = 10;
arr[2] = 30;
print arr[0];
print arr[1];
print arr[2];
' "10
2
30"

check "index assignment in loop" '
let arr = [0, 0, 0, 0, 0];
for (let i = 0; i < 5; i += 1) {
    arr[i] = i * i;
}
print arr[0];
print arr[3];
print arr[4];
' "0
9
16"

check "index assignment preserves other elements" '
let arr = [10, 20, 30, 40, 50];
arr[2] = 99;
let sum = 0;
for (x in arr) { sum += x; }
print sum;
' "219"

###############################################################################
# Section 9: Array mutation - push builtin
###############################################################################
check "basic push" '
let arr = [];
push(arr, 10);
push(arr, 20);
push(arr, 30);
print len(arr);
print arr[0];
print arr[2];
' "3
10
30"

check "push returns new length" '
let arr = [];
print push(arr, 10);
print push(arr, 20);
print len(arr);
' "1
2
2"

check "push in loop" '
let arr = [];
for (let i = 1; i <= 5; i += 1) {
    push(arr, i * 10);
}
print len(arr);
print arr[4];
' "5
50"

check "push and index assign combined" '
let arr = [];
push(arr, 1);
push(arr, 2);
push(arr, 3);
arr[1] = 20;
print arr[0];
print arr[1];
print arr[2];
print len(arr);
' "1
20
3
3"

check "push grows array for iteration" '
let arr = [];
push(arr, 100);
push(arr, 200);
push(arr, 300);
let sum = 0;
for (x in arr) { sum += x; }
print sum;
print len(arr);
' "600
3"

check "array mutation does not affect closure capture" '
let arr = [1, 2, 3];
let get_first = fn() { return arr[0]; };
arr[0] = 99;
print get_first();
print arr[0];
' "99
99"

check_fail "index assignment out of bounds fails" '
let arr = [1, 2, 3];
arr[5] = 9;
'

check_fail "index assignment lhs must be variable indexing" '
let make = fn() { return [1, 2, 3]; };
make()[0] = 9;
'

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="
if [ "$PASSED" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
echo "$REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
