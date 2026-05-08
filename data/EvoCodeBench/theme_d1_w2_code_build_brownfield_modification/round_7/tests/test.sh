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

check_stderr() {
    local name=$1
    local program=$2
    local expected_stderr=$3
    local expected_exit=$4
    TOTAL=$((TOTAL + 1))
    set +e
    actual_stderr=$(echo "$program" | timeout 10 ./minicc /dev/stdin 2>&1 1>/dev/null)
    actual_exit=$?
    if [ "$actual_stderr" = "$expected_stderr" ] && [ "$actual_exit" = "$expected_exit" ]; then
        echo "PASS: $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL: $name"
        echo "  expected stderr: $expected_stderr"
        echo "  actual stderr: $actual_stderr"
        echo "  expected exit: $expected_exit, actual exit: $actual_exit"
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
# Section 2: Prior feature regressions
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

check "capture by reference" '
let n = 10;
let get = fn() { return n; };
n = 20;
print get();
' "20"

###############################################################################
# Section 3: Basic throw/catch
###############################################################################
check "basic try/catch with string" '
try {
    throw "oops";
} catch(e) {
    print e;
}
' "oops"

check "try body no throw" '
try {
    print "ok";
} catch(e) {
    print "bad";
}
print "after";
' "ok
after"

check "throw integer" '
try {
    throw 42;
} catch(e) {
    print e;
}
' "42"

check "throw boolean" '
try {
    throw true;
} catch(e) {
    print e;
}
' "true"

check "code after try/catch runs" '
try {
    throw "fail";
} catch(e) {
    print "caught";
}
print "continues";
' "caught
continues"

check "catch variable is the thrown value" '
try {
    throw "hello world";
} catch(msg) {
    print "got: " + msg;
}
' "got: hello world"

###############################################################################
# Section 4: Throw through function calls
###############################################################################
check "throw from function" '
fn fail() {
    throw "error from function";
}
try {
    fail();
    print "not reached";
} catch(e) {
    print "caught: " + e;
}
' "caught: error from function"

check "throw from nested function" '
fn inner() {
    throw "deep";
}
fn outer() {
    inner();
    print "not reached outer";
}
try {
    outer();
    print "not reached top";
} catch(e) {
    print "caught: " + e;
}
' "caught: deep"

check "throw after some work in function" '
fn check_val(n) {
    if (n < 0) { throw "negative: " + n; }
    return n * 2;
}
try {
    print check_val(5);
    print check_val(-3);
} catch(e) {
    print e;
}
' "10
negative: -3"

check "function returns normally in try" '
fn safe(x) {
    return x + 1;
}
try {
    let r = safe(10);
    print r;
} catch(e) {
    print "error";
}
print "done";
' "11
done"

check "throw skips remaining try body" '
try {
    print "before";
    throw "stop";
    print "after";
} catch(e) {
    print e;
}
' "before
stop"

###############################################################################
# Section 5: Interaction with closures, hashmaps, loops
###############################################################################
check "throw inside closure in try" '
let fail = fn() { throw "closure error"; };
try {
    fail();
} catch(e) {
    print e;
}
' "closure error"

check "throw hashmap value" '
try {
    throw {"code": 404, "msg": "not found"};
} catch(e) {
    print e.code;
    print e.msg;
}
' "404
not found"

check "throw array value" '
try {
    throw [1, 2, 3];
} catch(e) {
    let sum = 0;
    for (x of e) { sum += x; }
    print sum;
}
' "6"

check "try/catch inside loop" '
let total = 0;
for (let i = 0; i < 5; i += 1) {
    try {
        if (i == 3) { throw "skip"; }
        total += i;
    } catch(e) {
        total += 100;
    }
}
print total;
' "107"

check "throw inside for..of" '
fn process(items) {
    let result = 0;
    for (x of items) {
        if (x < 0) { throw "negative: " + x; }
        result += x;
    }
    return result;
}
try {
    print process([1, 2, -5, 4]);
} catch(e) {
    print e;
}
' "negative: -5"

###############################################################################
# Section 6: Nested try/catch and rethrow
###############################################################################
check "nested try/catch" '
try {
    try {
        throw "inner";
    } catch(e) {
        print "inner caught: " + e;
        throw "rethrown";
    }
} catch(e) {
    print "outer caught: " + e;
}
' "inner caught: inner
outer caught: rethrown"

check "nested try inner handles outer continues" '
try {
    print "a";
    try {
        print "b";
        throw "x";
    } catch(e) {
        print "caught " + e;
    }
    print "c";
} catch(e) {
    print "outer: " + e;
}
print "d";
' "a
b
caught x
c
d"

check "try/catch with closure and capture by ref" '
fn make_thrower() {
    let count = 0;
    let inc_and_maybe_throw = fn() {
        count = count + 1;
        if (count >= 3) { throw "limit: " + count; }
        return count;
    };
    return inc_and_maybe_throw;
}
let f = make_thrower();
try {
    print f();
    print f();
    print f();
} catch(e) {
    print e;
}
' "1
2
limit: 3"

check "deeply nested function throw" '
fn a() { throw "from a"; }
fn b() { a(); }
fn c() { b(); }
fn d() { c(); }
try {
    d();
} catch(e) {
    print e;
}
' "from a"

###############################################################################
# Section 7: Uncaught exception and edge cases
###############################################################################
check_stderr "uncaught exception" '
throw "fatal";
' "uncaught exception: fatal" "255"

check_stderr "uncaught array exception prints value" '
throw [1, 2, 3];
' "uncaught exception: [1, 2, 3]" "255"

check "multiple sequential try/catch" '
try {
    throw "first";
} catch(e) {
    print e;
}
try {
    throw "second";
} catch(e) {
    print e;
}
try {
    print "third ok";
} catch(e) {
    print "nope";
}
' "first
second
third ok"

check "throw in catch of same try does not self-catch" '
let result = "none";
try {
    try {
        throw "a";
    } catch(e) {
        throw "b";
    }
} catch(e) {
    result = e;
}
print result;
' "b"

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="
if [ "$PASSED" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
echo "$REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
