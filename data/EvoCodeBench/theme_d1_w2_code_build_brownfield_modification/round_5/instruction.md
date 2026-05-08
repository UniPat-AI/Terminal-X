Closures currently capture variables by value (snapshot at creation time). This prevents useful patterns like counters and accumulators. Change closures to capture by **reference**: a closure shares the same variable binding as its enclosing scope. Mutations made inside the closure are visible outside, and mutations made outside after the closure was created are visible inside.

**Before (current broken behavior):**
```
let n = 10;
let get = fn() { return n; };
n = 20;
print get();   // currently prints 10 (by-value capture)
```

**After (correct reference behavior):**
```
let n = 10;
let get = fn() { return n; };
n = 20;
print get();   // should print 20 (by-reference capture)
```

**Stateful closures now work:**
```
fn make_counter(start) {
    let count = start;
    let inc = fn() { count = count + 1; return count; };
    let get = fn() { return count; };
    return [inc, get];
}
let fns = make_counter(0);
let inc = fns[0];
let get = fns[1];
print inc();   // 1
print inc();   // 2
print get();   // 2 (sees mutation from inc)
```

**Multiple closures sharing state:**

When multiple closures are created in the same scope, they share the same captured variables. Changes through one closure are visible through the other:

```
fn make_pair() {
    let val = 0;
    let setter = fn(x) { val = x; };
    let getter = fn() { return val; };
    return [setter, getter];
}
let p = make_pair();
let set = p[0];
let get = p[1];
set(42);
print get();   // 42
```

**Implementation note:** The key change is that the closure and its enclosing scope must share the same storage location for captured variables. When a variable is captured, both the closure and the outer function refer to the same cell. Assigning to the variable in either context updates the shared cell.

**Interaction with arrays/hashmaps:** Since arrays and hashmaps are already reference types (shared storage), capture-by-reference doesn't change their behavior — they already share mutations. The change only affects scalar values (integers, strings, booleans) which previously were copied as snapshots.

**Scope lifetime:** Captured variables live as long as any closure referencing them exists. A function's local variables are not destroyed when the function returns if a closure still references them.
