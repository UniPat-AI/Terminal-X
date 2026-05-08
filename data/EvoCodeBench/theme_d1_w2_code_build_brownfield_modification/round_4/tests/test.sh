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
# Section 2: Prior round features (regression)
###############################################################################
check "for loop basic sum" '
let sum = 0;
for (let i = 1; i <= 10; i += 1) {
    sum += i;
}
print sum;
' "55"

check "closures still work" '
fn make_adder(n) {
    return fn(x) { return x + n; };
}
let add5 = make_adder(5);
print add5(3);
' "8"

check "short-circuit still works" '
fn side() { print "bad"; return 1; }
let x = 0 && side();
print x;
' "0"

check "for..in iterates indices" '
let arr = [10, 20, 30];
let sum = 0;
for (i in arr) { sum += i; }
print sum;
' "3"

check "for..of iterates values" '
let arr = [10, 20, 30];
let sum = 0;
for (x of arr) { sum += x; }
print sum;
' "60"

check "string coercion" '
let s = "count: " + 5;
print s;
' "count: 5"

###############################################################################
# Section 3: Hashmap literal and dot access
###############################################################################
check "hashmap literal and dot read" '
let obj = {"name": "Alice", "age": 30};
print obj.name;
print obj.age;
' "Alice
30"

check "empty hashmap" '
let obj = {};
print len(keys(obj));
' "0"

check "hashmap bracket read" '
let obj = {"x": 10, "y": 20};
let k = "x";
print obj[k];
print obj["y"];
' "10
20"

check "hashmap dot assign" '
let obj = {"a": 1};
obj.a = 99;
obj.b = 42;
print obj.a;
print obj.b;
' "99
42"

check "hashmap bracket assign" '
let obj = {"x": 1};
obj["x"] = 100;
obj["new"] = 200;
print obj["x"];
print obj["new"];
' "100
200"

check "hashmap bracket key coercion" '
let obj = {"1": "one"};
print obj[1];
obj[false] = 20;
print obj["false"];
' "one
20"

###############################################################################
# Section 4: Hashmap builtins
###############################################################################
check "keys builtin" '
let obj = {"a": 1, "b": 2, "c": 3};
let k = keys(obj);
print len(k);
print k[0];
print k[1];
print k[2];
' "3
a
b
c"

check "has builtin" '
let obj = {"x": 10, "y": 20};
print has(obj, "x");
print has(obj, "z");
' "true
false"

check "delete builtin" '
let obj = {"a": 1, "b": 2, "c": 3};
print delete(obj, "b");
print delete(obj, "z");
print len(keys(obj));
' "true
false
2"

check "len of hashmap via keys" '
let obj = {"a": 1, "b": 2, "c": 3};
print len(keys(obj));
' "3"

###############################################################################
# Section 5: Hashmap iteration with for..in
###############################################################################
check "for..in on hashmap iterates keys" '
let obj = {"x": 10, "y": 20, "z": 30};
let seen = 0;
for (k in obj) {
    if (k == "x" || k == "y" || k == "z") {
        seen += 1;
    }
}
print seen;
' "3"

check "for..in hashmap with value access" '
let obj = {"a": 1, "b": 2, "c": 3};
let sum = 0;
for (k in obj) {
    sum += obj[k];
}
print sum;
' "6"

###############################################################################
# Section 6: Hashmap nesting and complex usage
###############################################################################
check "nested hashmap access" '
let data = {"items": [10, 20, 30], "count": 3};
print data.items[1];
print data.count;
' "20
3"

check "hashmap with closures" '
fn make_counter(start) {
    return {"val": start};
}
let c = make_counter(5);
print c.val;
' "5"

check "hashmap in array" '
let items = [{"name": "a", "val": 1}, {"name": "b", "val": 2}];
for (item of items) {
    print item.name + ": " + item.val;
}
' "a: 1
b: 2"

check "hashmap with string comparison" '
let obj = {"apple": 1, "banana": 2, "cherry": 3};
let count = 0;
let sum = 0;
for (k in obj) {
    if (k > "b") {
        count += 1;
        sum += obj[k];
    }
}
print count;
print sum;
' "2
5"

check "hashmap truthiness" '
let empty = {};
let full = {"a": 1};
if (full) { print "full is truthy"; }
if (!empty) { print "empty is falsy"; }
' "full is truthy
empty is falsy"

check "hashmap alias shares mutations" '
let obj = {"a": 1};
let alias = obj;
alias.b = 2;
print obj.b;
print len(keys(obj));
print delete(alias, "a");
print has(obj, "a");
' "2
2
true
false"

check "closure captures hashmap by reference" '
let obj = {"a": 1};
let get_b = fn() { return obj.b; };
let put_c = fn() { obj["c"] = 3; };
obj.b = 7;
print get_b();
put_c();
print obj.c;
' "7
3"

###############################################################################
# Section 7: Combined features
###############################################################################
check "hashmap with for..of and closures" '
fn make_multiplier(factor) {
    return fn(x) { return x * factor; };
}
let ops = {"double": 2, "triple": 3};
let dbl = make_multiplier(ops.double);
let trp = make_multiplier(ops.triple);
print dbl(5);
print trp(5);
' "10
15"

check "build hashmap dynamically" '
let obj = {};
for (let i = 0; i < 3; i += 1) {
    obj["key" + i] = i * 10;
}
print obj["key0"];
print obj["key1"];
print obj["key2"];
print len(keys(obj));
' "0
10
20
3"

check "delete and iterate" '
let obj = {"a": 1, "b": 2, "c": 3, "d": 4};
delete(obj, "b");
delete(obj, "d");
let count = 0;
let sum = 0;
for (k in obj) {
    count += 1;
    sum += obj[k];
}
print count;
print sum;
' "2
4"

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="
if [ "$PASSED" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
echo "$REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
