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
    if echo "$program" | timeout 10 ./minicc /dev/stdin >/dev/null 2>/dev/null; then
        echo "FAIL: $name"
        echo "  expected failure but program succeeded"
    else
        echo "PASS: $name"
        PASSED=$((PASSED + 1))
    fi
}

# First ensure it builds
make clean > /dev/null 2>&1
make > /dev/null 2>&1
if [ $? -ne 0 ]; then
    echo "FAIL: build failed"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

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

check "break and continue" '
let sum = 0;
for (let i = 0; i < 10; i += 1) {
    if (i == 7) { break; }
    if (i % 2 == 0) { continue; }
    sum += i;
}
print sum;
' "9"

check "short-circuit AND" '
let x = 0 && 99;
print x;
let y = 1 && 42;
print y;
' "0
42"

check "closures and len" '
fn make_adder(n) { return fn(x) { return x + n; }; }
let add5 = make_adder(5);
print add5(10);
let arr = [1, 2, 3];
print len(arr);
' "15
3"

check "array mutation" '
let arr = [1, 2, 3];
arr[1] = 20;
push(arr, 40);
print arr[1];
print len(arr);
' "20
4"

check "hash maps" '
let obj = {"a": 1, "b": 2};
obj.c = 3;
print obj.a;
print has(obj, "c");
print len(keys(obj));
' "1
true
3"

check "capture by reference" '
let n = 10;
let get = fn() { return n; };
n = 20;
print get();
' "20"

check "for..of values" '
let arr = [10, 20, 30];
let sum = 0;
for (v of arr) { sum += v; }
print sum;
' "60"

###############################################################################
# Section 3: Array destructuring
###############################################################################
check "array destructuring basic" '
let arr = [10, 20, 30];
let [a, b, c] = arr;
print a;
print b;
print c;
' "10
20
30"

check "array destructuring from literal" '
let [x, y] = [100, 200];
print x;
print y;
' "100
200"

check "array destructuring extra elements ignored" '
let [a, b] = [1, 2, 3, 4, 5];
print a;
print b;
' "1
2"

check "array destructuring fewer elements gives null" '
let [a, b, c] = [10, 20];
print a;
print b;
print c;
' "10
20
null"

check "array destructuring with rest" '
let arr = [1, 2, 3, 4, 5];
let [first, ...rest] = arr;
print first;
print len(rest);
print rest[0];
print rest[3];
' "1
4
2
5"

check "array destructuring rest empty" '
let [a, ...rest] = [42];
print a;
print len(rest);
' "42
0"

###############################################################################
# Section 4: Object destructuring
###############################################################################
check "object destructuring basic" '
let obj = {"x": 10, "y": 20, "z": 30};
let {x, y, z} = obj;
print x;
print y;
print z;
' "10
20
30"

check "object destructuring missing field" '
let obj = {"a": 1};
let {a, b} = obj;
print a;
print b;
' "1
null"

check "object destructuring with computed map" '
let obj = {};
obj.name = "Alice";
obj.age = 30;
let {name, age} = obj;
print name;
print age;
' "Alice
30"

check "object destructuring with bracket assignment" '
let obj = {};
obj["name"] = "Alice";
obj["age"] = 30;
let {name, age} = obj;
print name;
print age;
' "Alice
30"

###############################################################################
# Section 5: Spread in array literals
###############################################################################
check "spread in array literal" '
let a = [1, 2, 3];
let b = [4, 5];
let combined = [...a, ...b];
print len(combined);
print combined[0];
print combined[4];
' "5
1
5"

check "spread mixed with values" '
let mid = [20, 30];
let arr = [10, ...mid, 40];
print len(arr);
print arr[0];
print arr[1];
print arr[3];
' "4
10
20
40"

check "spread empty array" '
let empty = [];
let arr = [1, ...empty, 2];
print len(arr);
print arr[0];
print arr[1];
' "2
1
2"

check "spread in function call" '
fn add3(a, b, c) { return a + b + c; }
let args = [10, 20, 30];
print add3(...args);
' "60"

check "spread mixed args in call" '
fn f(a, b, c, d) { return a + b + c + d; }
let pair = [2, 3];
print f(1, ...pair, 4);
' "10"

check_fail "spread in array literal requires array" '
let x = 1;
let arr = [...x];
'

check_fail "spread in function call requires array" '
fn f(a) { return a; }
let x = 1;
print f(...x);
'

###############################################################################
# Section 6: Rest parameters
###############################################################################
check "rest parameter basic" '
fn sum(first, ...rest) {
    let total = first;
    for (v of rest) {
        total += v;
    }
    return total;
}
print sum(1, 2, 3, 4, 5);
' "15"

check "rest parameter empty" '
fn f(a, ...rest) {
    print a;
    print len(rest);
}
f(42);
' "42
0"

check "rest parameter with array operations" '
fn head_tail(...args) {
    let h = args[0];
    let t = len(args);
    print h;
    print t;
}
head_tail(10, 20, 30, 40);
' "10
4"

###############################################################################
# Section 7: Combined features
###############################################################################
check "destructure then spread" '
let arr = [1, 2, 3, 4, 5];
let [first, second, ...rest] = arr;
let rebuilt = [first * 10, second * 10, ...rest];
print len(rebuilt);
print rebuilt[0];
print rebuilt[1];
print rebuilt[2];
' "5
10
20
3"

check "rest param with destructuring" '
fn process(...items) {
    let [a, b, ...tail] = items;
    print a;
    print b;
    print len(tail);
}
process(10, 20, 30, 40);
' "10
20
2"

check "object destructure in function" '
fn get_coords(obj) {
    let {x, y} = obj;
    return x + y;
}
let point = {"x": 3, "y": 4};
print get_coords(point);
' "7"

check "spread call with rest param" '
fn total(...nums) {
    let s = 0;
    for (v of nums) { s += v; }
    return s;
}
let data = [10, 20, 30];
print total(...data);
print total(1, ...data, 2);
' "60
63"

check "destructured variables are regular locals" '
let [a, b] = [10, 20];
let f = fn() { return a + b; };
a += 5;
b *= 2;
print f();
print a;
print b;
' "55
15
40"

check_fail "destructured variables follow block scope" '
if (true) {
    let [x] = [42];
    print x;
}
print x;
'

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="

mkdir -p /logs/verifier
if [ $TOTAL -eq 0 ]; then
    echo "0.0" > /logs/verifier/reward.txt
elif [ $PASSED -eq $TOTAL ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    reward=$(python3 -c "print(round($PASSED / $TOTAL, 4))")
    echo "$reward" > /logs/verifier/reward.txt
fi

cat /logs/verifier/reward.txt
