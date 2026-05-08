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

check "closure mutates outer" '
let count = 0;
let inc = fn() { count = count + 1; };
inc();
inc();
inc();
print count;
' "3"

###############################################################################
# Section 3: String property - length
###############################################################################
check "str.length basic" '
let s = "hello";
print s.length;
' "5"

check "empty string length" '
print "".length;
' "0"

check "str.length on expression" '
let greeting = "hi there";
print greeting.length;
' "8"

check_fail "length is a property not a method" '
print "hello".length();
'

###############################################################################
# Section 4: String methods
###############################################################################
check "split basic" '
let csv = "a,b,c";
let parts = csv.split(",");
print len(parts);
print parts[0];
print parts[1];
print parts[2];
' "3
a
b
c"

check "split empty delim" '
let parts = "abc".split("");
print len(parts);
print parts[0];
print parts[1];
print parts[2];
' "3
a
b
c"

check "indexOf found" '
print "hello world".indexOf("world");
' "6"

check "indexOf not found" '
print "hello".indexOf("xyz");
' "-1"

check "replace" '
print "hello world".replace("world", "there");
' "hello there"

check "replace not found leaves unchanged" '
print "hello".replace("xyz", "abc");
' "hello"

check "methods return new value without mutating original" '
let s = "hello world";
let r = s.replace("world", "there");
print s;
print r;
' "hello world
hello there"

check "startsWith true" '
print "hello".startsWith("hel");
' "true"

check "endsWith false" '
print "hello".endsWith("xyz");
' "false"

check "slice" '
print "hello".slice(1, 3);
' "el"

check "toUpper" '
print "Hello World".toUpper();
' "HELLO WORLD"

check "toLower" '
print "Hello World".toLower();
' "hello world"

check "trim" '
print "  hi there  ".trim();
' "hi there"

###############################################################################
# Section 5: Chaining and combined features
###############################################################################
check "chain trim and toLower" '
let s = "  Hello, World!  ";
print s.trim().toLower();
' "hello, world!"

check "split then index" '
print "a-b-c".split("-")[1];
' "b"

check "slice then toUpper" '
print "hello".slice(0, 3).toUpper();
' "HEL"

check "hashmap dot still works with string method" '
let obj = {"name": "Alice"};
print obj.name;
print obj.name.length;
print obj.name.toUpper();
' "Alice
5
ALICE"

check "length in arithmetic" '
let s = "test";
let n = s.length + 10;
print n;
' "14"

check "method result in condition" '
let s = "hello world";
if (s.startsWith("hello")) {
    print "yes";
}
if (s.endsWith("nope")) {
    print "no";
} else {
    print "correct";
}
' "yes
correct"

###############################################################################
# Section 6: Edge cases - replace first only
###############################################################################
check "replace first occurrence only" '
print "banana".replace("na", "X");
' "baXna"

check "replace first in longer string" '
let s = "aababc";
print s.replace("ab", "X");
' "aXabc"

check "replace chain applies separately" '
let s = "aaaa";
let r = s.replace("aa", "X");
print r;
print r.replace("a", "Y");
' "Xaa
XYa"

###############################################################################
# Section 7: Edge cases - trim and prefix/suffix
###############################################################################
check "trim removes tabs and newlines" '
print "\n\t hello \t\n".trim();
' "hello"

check "startsWith full string" '
print "hello".startsWith("hello");
' "true"

check "endsWith full string" '
print "hello".endsWith("hello");
' "true"

check "split no match returns one element" '
let parts = "hello".split(",");
print len(parts);
print parts[0];
' "1
hello"

###############################################################################
# Section 8: Method on complex expressions
###############################################################################
check "method on array element" '
let arr = ["hello", "world"];
print arr[1].toUpper();
print arr[0].length;
' "WORLD
5"

check "split then method on element" '
let x = "hello world".split(" ")[0].toUpper();
print x;
' "HELLO"

check "hashmap value method chain" '
let data = {"msg": "  Hello  "};
print data.msg.trim().toLower();
' "hello"

check "method on coerced string" '
let n = 42;
let s = "" + n;
print s.length;
' "2"

check "indexOf on split result" '
let parts = "a,b,c".split(",");
print parts[1].indexOf("b");
' "0"

###############################################################################
# Results
###############################################################################
echo ""
echo "=== Results: $PASSED / $TOTAL ==="
if [ "$PASSED" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
echo "$REWARD"
mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
