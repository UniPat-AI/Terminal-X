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

###############################################################################
# Section 1: Existing file-based tests (must still pass)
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
# Section 2: Prior features (regression)
###############################################################################
check "for loop" '
let sum = 0;
for (let i = 1; i <= 5; i += 1) { sum += i; }
print sum;
' "15"

check "closures basic" '
let double = fn(x) { return x * 2; };
print double(7);
' "14"

check "make_adder still works" '
fn make_adder(n) {
    return fn(x) { return x + n; };
}
let add5 = make_adder(5);
print add5(3);
print add5(10);
' "8
15"

check "short-circuit" '
fn side() { print "bad"; return 1; }
let x = 0 && side();
print x;
' "0"

check "for..in indices" '
let arr = [10, 20, 30];
let sum = 0;
for (i in arr) { sum += i; }
print sum;
' "3"

check "for..of values" '
let arr = [10, 20, 30];
let sum = 0;
for (x of arr) { sum += x; }
print sum;
' "60"

check "string coercion" '
print "val: " + 42;
' "val: 42"

check "hashmap basics" '
let obj = {"a": 1, "b": 2};
print obj.a;
print obj["b"];
' "1
2"

###############################################################################
# Section 3: Capture by reference (conflict - was by value)
###############################################################################
check "capture sees later mutation" '
let n = 10;
let get = fn() { return n; };
n = 20;
print get();
' "20"

check "closure mutates outer variable" '
let count = 0;
let inc = fn() { count = count + 1; };
inc();
inc();
inc();
print count;
' "3"

check "make_counter pattern" '
fn make_counter(start) {
    let count = start;
    let inc = fn() { count = count + 1; return count; };
    let get = fn() { return count; };
    return [inc, get];
}
let fns = make_counter(0);
let inc = fns[0];
let get = fns[1];
print inc();
print inc();
print get();
' "1
2
2"

check "setter/getter pair" '
fn make_pair() {
    let val = 0;
    let set = fn(x) { val = x; };
    let get = fn() { return val; };
    return [set, get];
}
let p = make_pair();
let setter = p[0];
let getter = p[1];
setter(42);
print getter();
setter(99);
print getter();
' "42
99"

check "closure in loop captures final value" '
let fns = [];
for (let i = 0; i < 3; i += 1) {
    let captured = i;
    push(fns, fn() { return captured; });
}
for (f of fns) {
    print f();
}
' "0
1
2"

###############################################################################
# Section 4: Closure + other features combined
###############################################################################
check "closure with hashmap" '
fn make_store() {
    let data = {};
    let set = fn(k, v) { data[k] = v; };
    let get = fn(k) { return data[k]; };
    return [set, get];
}
let s = make_store();
let store_set = s[0];
let store_get = s[1];
store_set("x", 10);
store_set("y", 20);
print store_get("x");
print store_get("y");
' "10
20"

check "closure accumulator" '
fn make_acc() {
    let total = 0;
    return fn(x) { total = total + x; return total; };
}
let acc = make_acc();
print acc(5);
print acc(10);
print acc(3);
' "5
15
18"

check "nested closures share state" '
fn outer() {
    let x = 1;
    let inner = fn() {
        x = x + 10;
        return x;
    };
    inner();
    return x;
}
print outer();
' "11"

check "closure with string building" '
fn make_logger() {
    let log = "";
    let add = fn(msg) { log = log + msg + " "; };
    let get = fn() { return log; };
    return [add, get];
}
let l = make_logger();
let add_log = l[0];
let get_log = l[1];
add_log("hello");
add_log("world");
print get_log();
' "hello world "

###############################################################################
# Section 5: Edge cases - function parameter capture by reference
###############################################################################
check "function param mutated via closure" '
fn test(x) {
    let inc = fn() { x = x + 1; return x; };
    print inc();
    print inc();
    print x;
}
test(10);
' "11
12
12"

check "parameter capture survives return" '
fn factory(base) {
    return fn(x) { base = base + x; return base; };
}
let f = factory(100);
print f(1);
print f(2);
print f(3);
' "101
103
106"

###############################################################################
# Section 6: Loop capture without rebinding (classic trap)
###############################################################################
check "closures in loop share same variable" '
let fns = [];
let i = 0;
for (i = 0; i < 3; i += 1) {
    push(fns, fn() { return i; });
}
for (f of fns) { print f(); }
' "3
3
3"

check "while loop closure captures final" '
let fns = [];
let n = 0;
while (n < 4) {
    push(fns, fn() { return n; });
    n += 1;
}
for (f of fns) { print f(); }
' "4
4
4
4"

###############################################################################
# Section 7: Multi-level nested closure sharing
###############################################################################
check "three-level nested closure" '
fn outer() {
    let x = 0;
    let mid = fn() {
        let inner = fn() { x = x + 100; return x; };
        x = x + 10;
        return inner;
    };
    x = x + 1;
    let deep = mid();
    print x;
    print deep();
}
outer();
' "11
111"

check "closure returned from closure modifies shared state" '
fn make() {
    let x = 0;
    let a = fn() { x = x + 1; return x; };
    let b = fn() { return fn() { x = x + 10; return x; }; };
    return [a, b];
}
let pair = make();
let inc = pair[0];
let get_deeper = pair[1];
print inc();
let add10 = get_deeper();
print add10();
print inc();
' "1
11
12"

###############################################################################
# Section 8: Capture interaction with shadowing and scope
###############################################################################
check "inner let shadows but outer still captured" '
let x = 1;
let get_outer = fn() { return x; };
fn test() {
    let x = 999;
    print x;
}
test();
x = 42;
print get_outer();
' "999
42"

check "capture in conditional branch" '
let result = 0;
let setter = fn(v) { result = v; };
if (true) {
    setter(77);
}
print result;
' "77"

check "multiple closures interleaved mutations" '
fn make_pair() {
    let v = 0;
    let add = fn(x) { v = v + x; return v; };
    let mul = fn(x) { v = v * x; return v; };
    return [add, mul];
}
let p = make_pair();
let add = p[0];
let mul = p[1];
print add(5);
print mul(3);
print add(1);
' "5
15
16"

###############################################################################
# Section 9: Closure mutation affects control flow
###############################################################################
check "closure mutation affects while loop" '
let i = 0;
let skip = fn() { i = i + 1; };
let results = [];
while (i < 5) {
    push(results, i);
    if (i == 2) { skip(); }
    i = i + 1;
}
for (x of results) { print x; }
' "0
1
2
4"

check "closure skips for-loop iterations" '
let results = [];
let j = 0;
let bump = fn() { j = j + 2; };
for (j = 0; j < 10; j += 1) {
    push(results, j);
    if (j == 3) { bump(); }
}
for (x of results) { print x; }
' "0
1
2
3
6
7
8
9"

###############################################################################
# Section 10: For-let shared binding and type changes
###############################################################################
check "for-let captures shared binding" '
let fns = [];
for (let i = 0; i < 3; i += 1) {
    push(fns, fn() { return i; });
}
for (f of fns) { print f(); }
' "3
3
3"

check "cell holds different types" '
let x = 42;
let get = fn() { return x; };
print get();
x = "hello";
print get();
x = true;
print get();
' "42
hello
true"

###############################################################################
# Section 11: Compound assignment and complex interactions
###############################################################################
check "compound += through cell" '
let total = 0;
let add = fn(x) { total += x; };
add(5);
add(10);
add(3);
print total;
' "18"

check "sequential compound ops through cell" '
let v = 1;
let double = fn() { v = v * 2; };
let add_one = fn() { v += 1; };
double();
print v;
add_one();
print v;
double();
print v;
add_one();
print v;
' "2
3
6
7"

check "captured var as array index" '
let idx = 0;
let next = fn() { let old = idx; idx = idx + 1; return old; };
let arr = [10, 20, 30, 40];
print arr[next()];
print arr[next()];
print arr[next()];
' "10
20
30"

###############################################################################
# Section 12: Deep nesting and closure-captures-closure
###############################################################################
check "four-level nested closure mutation" '
fn level1() {
    let x = 0;
    let level2 = fn() {
        let level3 = fn() {
            let level4 = fn() {
                x = x + 1000;
                return x;
            };
            x = x + 100;
            return level4;
        };
        x = x + 10;
        return level3;
    };
    x = x + 1;
    let l3 = level2();
    print x;
    let l4 = l3();
    print x;
    print l4();
}
level1();
' "11
111
1111"

check "closure captures another closure" '
let make = fn(n) { return fn() { return n; }; };
let getter = make(42);
let wrapper = fn() { return getter(); };
print wrapper();
getter = make(99);
print wrapper();
' "42
99"

check "factory independence" '
fn counter(start) {
    let n = start;
    return fn() { n = n + 1; return n; };
}
let a = counter(0);
let b = counter(100);
print a();
print b();
print a();
print b();
' "1
101
2
102"

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="
if [ "$PASSED" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
echo "$REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
