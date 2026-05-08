Add destructuring assignment and spread/rest operators to the Mini language.

**Array destructuring in `let` statements:**

Unpack array elements into individual variables in a single `let`:

```
let arr = [10, 20, 30];
let [a, b, c] = arr;
print a;  // 10
print b;  // 20
print c;  // 30
```

If the array has more elements than variables, the extra elements are ignored. If the array has fewer elements than variables, the extra variables receive `null`.

**Rest element in array destructuring:**

Use `...name` as the last element in an array destructuring pattern to collect remaining elements into a new array:

```
let arr = [1, 2, 3, 4, 5];
let [first, second, ...rest] = arr;
print first;     // 1
print second;    // 2
print len(rest); // 3
print rest[0];   // 3
print rest[2];   // 5
```

If there are no remaining elements, the rest variable is an empty array.

**Object destructuring in `let` statements:**

Extract named fields from a hash map into local variables:

```
let obj = {"x": 10, "y": 20, "z": 30};
let {x, y, z} = obj;
print x;  // 10
print y;  // 20
print z;  // 30
```

Each name in the pattern becomes a local variable, initialized from the corresponding field of the hash map (looked up by string key matching the variable name). If a field doesn't exist, the variable receives `null`.

**Spread in array literals:**

Use `...expr` inside array literal brackets to splice the elements of an array into the new array:

```
let a = [1, 2, 3];
let b = [4, 5];
let combined = [...a, 0, ...b];
print len(combined);  // 6
print combined[0];    // 1
print combined[3];    // 0
print combined[4];    // 4
```

The spread expression must evaluate to an array at runtime.

**Rest parameters in function definitions:**

Use `...name` as the last parameter in a function definition to collect all extra arguments into an array:

```
fn sum(first, ...rest) {
    let total = first;
    for (x of rest) {
        total += x;
    }
    return total;
}
print sum(1, 2, 3, 4, 5);  // 15
```

If the function is called with exactly the number of non-rest parameters, the rest parameter is an empty array.

**Spread in function calls:**

Use `...expr` in a function call to expand an array's elements as individual arguments:

```
fn add3(a, b, c) { return a + b + c; }
let args = [10, 20, 30];
print add3(...args);  // 60
```

The spread expression must evaluate to an array at runtime. Multiple spreads and regular arguments can be mixed:

```
fn f(a, b, c, d) { return a + b + c + d; }
let pair = [2, 3];
print f(1, ...pair, 4);  // 10
```

**Interactions with existing features:**

- Destructured variables are regular locals: they can be captured by closures, used with compound assignment, etc.
- Spread and rest work with all array operations (push, len, for..of iteration).
- Object destructuring works with hash maps created via literal syntax or built up with dot/bracket assignment.
- Destructured variables go out of scope following normal block scoping rules.
