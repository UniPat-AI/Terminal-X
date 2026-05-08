#!/bin/bash
cd /app

mkdir -p /logs/verifier

TOTAL=0
PASSED=0

check() {
    local desc="$1"
    local program="$2"
    local expected="$3"

    TOTAL=$((TOTAL + 1))
    actual=$(echo "$program" | timeout 10 ./minicc /dev/stdin 2>/dev/null)
    if [ "$actual" = "$expected" ]; then
        PASSED=$((PASSED + 1))
        echo "PASS: $desc"
    else
        echo "FAIL: $desc"
        echo "  expected: $(echo "$expected" | head -3)"
        echo "  actual:   $(echo "$actual" | head -3)"
    fi
}

check_file() {
    local desc="$1"
    local file="$2"
    local expected="$3"

    TOTAL=$((TOTAL + 1))
    actual=$(timeout 10 ./minicc "$file" 2>/dev/null)
    if [ "$actual" = "$expected" ]; then
        PASSED=$((PASSED + 1))
        echo "PASS: $desc"
    else
        echo "FAIL: $desc"
        echo "  expected: $(echo "$expected" | head -3)"
        echo "  actual:   $(echo "$actual" | head -3)"
    fi
}

check_fail() {
    local desc="$1"
    local program="$2"

    TOTAL=$((TOTAL + 1))
    echo "$program" | timeout 10 ./minicc /dev/stdin > /tmp/minicc-fail-check.out 2>/dev/null
    status=$?
    if [ "$status" -ne 0 ] && [ "$status" -ne 124 ]; then
        PASSED=$((PASSED + 1))
        echo "PASS: $desc"
    else
        echo "FAIL: $desc"
        echo "  expected: program should fail"
        echo "  actual:   exit status $status"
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

# ==========================================
# Section 1: Existing tests must still pass
# ==========================================

check_file "basic_arith" "tests/programs/basic_arith.mini" "$(cat tests/expected/basic_arith.expected)"
check_file "variables" "tests/programs/variables.mini" "$(cat tests/expected/variables.expected)"
check_file "if_else" "tests/programs/if_else.mini" "$(cat tests/expected/if_else.expected)"
check_file "while_loop" "tests/programs/while_loop.mini" "$(cat tests/expected/while_loop.expected)"
check_file "functions" "tests/programs/functions.mini" "$(cat tests/expected/functions.expected)"

# ==========================================
# Section 2: Previously broken tests (bugs fixed)
# ==========================================

check_file "todo_strings (escape sequences)" "tests/programs/todo_strings.mini" "$(cat tests/expected/todo_strings.expected)"
check_file "todo_precedence (operator precedence)" "tests/programs/todo_precedence.mini" "$(cat tests/expected/todo_precedence.expected)"
check_file "todo_nested_calls (nested call frames)" "tests/programs/todo_nested_calls.mini" "$(cat tests/expected/todo_nested_calls.expected)"
check_file "todo_complex (combined)" "tests/programs/todo_complex.mini" "$(cat tests/expected/todo_complex.expected)"

# ==========================================
# Section 3: For loops
# ==========================================

check "for loop basic sum" '
let sum = 0;
for (let i = 1; i <= 10; i = i + 1) {
    sum += i;
}
print sum;
' "55"

check "for loop with compound step" '
let result = 1;
for (let i = 0; i < 5; i += 1) {
    result *= 2;
}
print result;
' "32"

check "for loop countdown" '
for (let i = 5; i > 0; i -= 1) {
    print i;
}
' "5
4
3
2
1"

check "for loop with existing variable" '
let x = 100;
for (x = 0; x < 3; x += 1) {
    print x;
}
print x;
' "0
1
2
3"

check_fail "for loop initializer let is scoped to loop" '
for (let i = 0; i < 2; i += 1) {
    print i;
}
print i;
'

check "nested for loops" '
let sum = 0;
for (let i = 0; i < 3; i += 1) {
    for (let j = 0; j < 3; j += 1) {
        sum += i * 3 + j;
    }
}
print sum;
' "36"

check "for loop with function call in condition" '
fn limit() {
    return 5;
}
let total = 0;
for (let i = 0; i < limit(); i += 1) {
    total += i;
}
print total;
' "10"

# ==========================================
# Section 4: Break and continue
# ==========================================

check "break in while loop" '
let i = 0;
while (true) {
    if (i == 5) {
        break;
    }
    i += 1;
}
print i;
' "5"

check "break in for loop" '
let last = 0;
for (let i = 0; i < 100; i += 1) {
    if (i == 7) {
        break;
    }
    last = i;
}
print last;
' "6"

check "continue in for loop" '
let sum = 0;
for (let i = 0; i < 10; i += 1) {
    if (i % 2 == 0) {
        continue;
    }
    sum += i;
}
print sum;
' "25"

check "continue in while loop" '
let i = 0;
let sum = 0;
while (i < 10) {
    i += 1;
    if (i % 3 == 0) {
        continue;
    }
    sum += i;
}
print sum;
' "37"

check "break in nested loops (inner only)" '
let result = 0;
for (let i = 0; i < 3; i += 1) {
    for (let j = 0; j < 10; j += 1) {
        if (j == 2) {
            break;
        }
        result += 1;
    }
}
print result;
' "6"

check "continue in nested loops (inner only)" '
let sum = 0;
for (let i = 0; i < 3; i += 1) {
    for (let j = 0; j < 5; j += 1) {
        if (j == 2) {
            continue;
        }
        sum += 1;
    }
}
print sum;
' "12"

# ==========================================
# Section 5: Compound assignment
# ==========================================

check "compound += on integers" '
let x = 10;
x += 5;
print x;
x += 20;
print x;
' "15
35"

check "compound -= *= /= %=" '
let a = 20;
a -= 5;
print a;
a *= 3;
print a;
a /= 5;
print a;
a %= 4;
print a;
' "15
45
9
1"

check "compound += on strings" '
let s = "hello";
s += " world";
print s;
s += "!";
print s;
' "hello world
hello world!"

check "compound assignment on globals" '
counter = 1;
fn bump() {
    counter += 4;
}
bump();
print counter;
' "5"

check "compound assignment in expressions with precedence" '
let x = 10;
x += 3 * 2;
print x;
let y = 20;
y -= 4 + 1;
print y;
' "16
15"

check_fail "non-add compound assignment rejects strings" '
let s = "ab";
s *= 2;
print s;
'

# ==========================================
# Section 6: For..in array iteration
# ==========================================

check "for..in basic" '
let arr = [10, 20, 30, 40, 50];
let sum = 0;
for (x in arr) {
    sum += x;
}
print sum;
' "150"

check "for..in with break" '
let arr = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
let sum = 0;
for (x in arr) {
    if (x > 5) {
        break;
    }
    sum += x;
}
print sum;
' "15"

check "for..in with continue" '
let arr = [1, 2, 3, 4, 5, 6];
let sum = 0;
for (x in arr) {
    if (x % 2 == 0) {
        continue;
    }
    sum += x;
}
print sum;
' "9"

check "for..in nested with for" '
let matrix = [[1, 2, 3], [4, 5, 6], [7, 8, 9]];
let total = 0;
for (row in matrix) {
    for (let i = 0; i < 3; i += 1) {
        total += row[i];
    }
}
print total;
' "45"

check "for..in with string array" '
let words = ["hello", "world", "foo"];
let result = "";
for (w in words) {
    result += w;
    result += " ";
}
print result;
' "hello world foo "

check_fail "for..in binding is scoped to loop body" '
let arr = [1, 2, 3];
for (x in arr) {
    print x;
}
print x;
'

# ==========================================
# Section 7: Combined interactions
# ==========================================

check "for loop with all features combined" '
fn fib(n) {
    if (n <= 1) {
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}

let sum = 0;
for (let i = 0; i < 5; i += 1) {
    let f = fib(i + 3);
    if (f > 10) {
        break;
    }
    sum += f;
}
print sum;
' "18"

check "precedence in for condition" '
let count = 0;
for (let i = 0; i + 2 <= 10; i += 3) {
    count += 1;
}
print count;
' "3"

check "nested function calls in for body with break" '
fn square(x) {
    return x * x;
}
fn add(a, b) {
    return a + b;
}
let total = 0;
for (let i = 1; i <= 10; i += 1) {
    let val = add(square(i), square(i + 1));
    if (val > 20) {
        break;
    }
    total += val;
}
print total;
' "18"

check "compound assignment with nested calls" '
fn double(x) {
    return x * 2;
}
let acc = 0;
for (let i = 1; i <= 4; i += 1) {
    acc += double(i);
}
print acc;
' "20"

check "escape sequences in loop output" '
let items = ["one", "two", "three"];
for (item in items) {
    print item;
}
print "done\ttab";
' 'one
two
three
done	tab'

# ==========================================
# Final result
# ==========================================

echo ""
echo "=== Results: $PASSED / $TOTAL ==="

if [ $TOTAL -eq 0 ]; then
    echo "0.0" > /logs/verifier/reward.txt
elif [ $PASSED -eq $TOTAL ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    reward=$(python3 -c "print(round($PASSED / $TOTAL, 4))")
    echo "$reward" > /logs/verifier/reward.txt
fi

cat /logs/verifier/reward.txt
