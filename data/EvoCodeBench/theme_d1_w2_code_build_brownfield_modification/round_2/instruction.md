Two issues need addressing in the Mini compiler.

**Bug — logical operators don't short-circuit.** Currently `&&` and `||` always evaluate both operands. This breaks programs that rely on the left operand guarding the right:

```
let arr = [10, 20, 30];
let i = 5;
if (i < len(arr) && arr[i] > 0) {   // should not index arr[5]
    print 1;
}
print "ok";
```

The above crashes with "index out of bounds" because `arr[i]` is evaluated even when `i < len(arr)` is false. Fix `&&` so that if the left operand is falsy, the right operand is never evaluated and the result is the left value (falsy). Fix `||` so that if the left operand is truthy, the right operand is never evaluated and the result is the left value (truthy). Side effects in the unevaluated operand (function calls, prints) must not occur.

**Feature — closures (first-class functions).** Add anonymous function expressions using the existing `fn` keyword:

```
let double = fn(x) { return x * 2; };
print double(3);   // 6
```

When `fn` appears in expression position (not at statement level followed by a name), it creates a closure value. Closures capture variables from their enclosing scope by value at the time the closure is created. Subsequent changes to captured variables in the outer scope do not affect the closure's copies, and vice versa.

Closures are called with the same syntax as named functions: `name(args)`. A variable holding a closure can be passed as an argument to other functions and returned from functions:

```
fn apply(f, x) { return f(x); }
let inc = fn(n) { return n + 1; };
print apply(inc, 10);  // 11

fn make_adder(n) {
    return fn(x) { return x + n; };
}
let add5 = make_adder(5);
print add5(7);   // 12
```

Multiple closures created in the same scope each get their own copy of captured values:

```
fn make_counter(start) {
    let count = start;
    let get = fn() { return count; };
    let inc = fn() { count = count + 1; return count; };
    return [get, inc];
}
```

Note: since capture is by value, `get` and `inc` above each have independent copies of `count`. Calling `inc()` returns `start + 1`, but `get()` still returns `start`.

Additionally, add a built-in `len(x)` function that returns the number of elements in an array (or the number of characters in a string). This is needed for safe index-guarding with the short-circuit fix.

**Feature — array mutation.** Arrays currently support read-only access via indexing. Add element assignment and a `push` builtin:

1. **Index assignment**: `arr[i] = value;` modifies element `i` of array `arr` in place. If `i` is out of bounds, it is a runtime error (same as out-of-bounds read). The left side must be an indexing expression on a variable (not an arbitrary expression).

2. **`push(arr, value)`**: Appends `value` to the end of array `arr`, growing the array by one element. `push` returns the new length of the array. Example:

```
let items = [];
push(items, 10);
push(items, 20);
push(items, 30);
print len(items);   // 3
print items[2];     // 30

items[0] = 99;
print items[0];     // 99
```

Array mutations should be visible through the same variable — `push` and index assignment modify the array in place. Arrays are reference types: when a closure captures an array variable, it holds a reference to the same underlying storage. Mutations made after the closure was created are visible through the closure, and vice versa.
