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
# Section 2: Round 1/2 features (must still pass)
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

check "continue in for loop" '
let sum = 0;
for (let i = 0; i < 10; i += 1) {
    if (i % 2 == 0) { continue; }
    sum += i;
}
print sum;
' "25"

check "compound assignment" '
let a = 10;
a += 5;
print a;
a *= 3;
print a;
' "15
45"

check "short-circuit AND" '
fn side() { print "bad"; return 1; }
let x = 0 && side();
print x;
' "0"

check "short-circuit OR" '
fn side() { print "bad"; return 1; }
let x = 1 || side();
print x;
' "1"

check "len builtin" '
let arr = [1, 2, 3, 4, 5];
print len(arr);
let s = "hello";
print len(s);
' "5
5"

check "basic closure" '
let double = fn(x) { return x * 2; };
print double(3);
print double(10);
' "6
20"

check "closure returned from function" '
fn make_adder(n) {
    return fn(x) { return x + n; };
}
let add5 = make_adder(5);
print add5(3);
' "8"

###############################################################################
# Section 3: for..in now iterates INDICES (conflict)
###############################################################################
check "for..in iterates indices" '
let arr = [10, 20, 30, 40, 50];
let sum = 0;
for (i in arr) {
    sum += i;
}
print sum;
' "10"

check "for..in with index access" '
let arr = [100, 200, 300];
for (i in arr) {
    print arr[i];
}
' "100
200
300"

check "for..in break with indices" '
let arr = [10, 20, 30, 40, 50];
let last = 0;
for (i in arr) {
    if (i >= 3) { break; }
    last = i;
}
print last;
' "2"

check "for..in continue with indices" '
let arr = [10, 20, 30, 40];
let sum = 0;
for (i in arr) {
    if (i % 2 == 0) { continue; }
    sum += arr[i];
}
print sum;
' "60"

###############################################################################
# Section 4: for..of iterates VALUES (new syntax)
###############################################################################
check "for..of basic" '
let arr = [10, 20, 30, 40, 50];
let sum = 0;
for (x of arr) {
    sum += x;
}
print sum;
' "150"

check "for..of with break" '
let arr = [5, 10, 15, 20, 25];
let sum = 0;
for (x of arr) {
    if (x > 10) { break; }
    sum += x;
}
print sum;
' "15"

check "for..of with continue" '
let arr = [1, 2, 3, 4, 5, 6];
let sum = 0;
for (x of arr) {
    if (x % 2 == 0) { continue; }
    sum += x;
}
print sum;
' "9"

check "for..of with closures" '
fn make_adder(n) {
    return fn(x) { return x + n; };
}
let fns = [make_adder(1), make_adder(2), make_adder(3)];
let sum = 0;
for (f of fns) {
    sum += f(10);
}
print sum;
' "36"

###############################################################################
# Section 5: String coercion with + (correction)
###############################################################################
check "string + int coercion" '
let s = "count: " + 5;
print s;
let t = 42 + " items";
print t;
' "count: 5
42 items"

check "int + string coercion" '
let x = 100;
let msg = x + " bottles";
print msg;
' "100 bottles"

check "string + bool coercion" '
let s = "flag is " + true;
print s;
let t = "value: " + false;
print t;
' "flag is true
value: false"

check "string concat still works" '
let s = "hello" + " " + "world";
print s;
' "hello world"

check "int + int unchanged" '
print 3 + 4;
print 10 + 20;
' "7
30"

###############################################################################
# Section 6: String comparison operators (correction)
###############################################################################
check "string less than" '
if ("apple" < "banana") { print "yes"; }
if ("banana" < "apple") { print "no"; }
print "done";
' "yes
done"

check "string greater than" '
if ("z" > "a") { print "yes"; }
if ("a" > "z") { print "no"; }
print "done";
' "yes
done"

check "string less or equal" '
if ("abc" <= "abd") { print "yes"; }
if ("abc" <= "abc") { print "eq"; }
if ("abd" <= "abc") { print "no"; }
print "done";
' "yes
eq
done"

check "string greater or equal" '
if ("xyz" >= "xyz") { print "eq"; }
if ("b" >= "a") { print "yes"; }
if ("a" >= "b") { print "no"; }
print "done";
' "eq
yes
done"

check "string equality still works" '
if ("hello" == "hello") { print "yes"; }
if ("hello" == "world") { print "no"; }
print "done";
' "yes
done"

###############################################################################
# Section 7: Combined features
###############################################################################
check "for..in with string coercion" '
let arr = [10, 20, 30];
let result = "";
for (i in arr) {
    result = result + i + " ";
}
print result;
' "0 1 2 "

check "for..of with string building" '
let words = ["hello", "world", "foo"];
let result = "";
for (w of words) {
    result = result + w + " ";
}
print result;
' "hello world foo "

check "closure with string coercion" '
fn make_greeting(prefix) {
    return fn(name) { return prefix + " " + name; };
}
let hello = make_greeting("Hello");
let bye = make_greeting("Bye");
print hello("Alice");
print bye("Bob");
' "Hello Alice
Bye Bob"

check "string comparison in sort check" '
fn is_sorted(a, b, c) {
    return a <= b && b <= c;
}
if (is_sorted("apple", "banana", "cherry")) { print "sorted"; }
if (is_sorted("cherry", "banana", "apple")) { print "wrong"; }
print "done";
' "sorted
done"

###############################################################################
# Section 8: Loop variable scoping
###############################################################################
check_fail "for..in binding is scoped to loop body" '
let arr = [10, 20, 30];
for (i in arr) {
    print i;
}
print i;
'

check_fail "for..of binding is scoped to loop body" '
let arr = [10, 20, 30];
for (x of arr) {
    print x;
}
print x;
'

###############################################################################
# Section 9: String coercion - left-to-right evaluation
###############################################################################
check "string then int then int coercion" '
let y = "start " + 1 + 2;
print y;
' "start 12"

check "int then int then string coercion" '
let x = 1 + 2 + " end";
print x;
' "3 end"

check "mixed coercion chain" '
let s = "items: " + 3 + " found";
print s;
' "items: 3 found"

###############################################################################
# Section 10: for..of building results into array
###############################################################################
check "for..of collect doubled values" '
let arr = [100, 200, 300];
let results = [];
for (x of arr) {
    push(results, x * 2);
}
for (r of results) { print r; }
' "200
400
600"

check "for..in with index used for string building" '
let arr = ["x", "y", "z"];
let out = "";
for (i in arr) {
    out = out + arr[i];
}
print out;
' "xyz"

check "closure captures in for..in loop" '
let fns = [];
let arr = [10, 20, 30];
for (i in arr) {
    let val = i;
    push(fns, fn() { return val; });
}
for (f of fns) { print f(); }
' "0
1
2"

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="
if [ "$PASSED" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
echo "$REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
