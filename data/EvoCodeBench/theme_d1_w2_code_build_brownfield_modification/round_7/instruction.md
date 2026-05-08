Add exception handling with `try`/`catch`/`throw` and stack unwinding.

**`throw expr;`** evaluates `expr` and throws the resulting value as an exception. Any value type can be thrown (string, integer, array, hashmap).

**`try { ... } catch(e) { ... }`** executes the try body. If a `throw` occurs anywhere inside the try body (including inside functions called from the try body), control transfers to the catch block with variable `e` bound to the thrown value. If no exception is thrown, the catch block is skipped.

`finally` is not required.

**Stack unwinding:** When `throw` is executed inside a function called (directly or indirectly) from within a try block, the VM must unwind the call stack: pop call frames until reaching the frame that contains the try block, restore the stack pointer, and jump to the catch handler. This means throw can cross function call boundaries.

**Uncaught exceptions:** If `throw` is executed and there is no enclosing `try`/`catch`, print the thrown value to stderr prefixed with `"uncaught exception: "` and exit with code -1 (255).

**Examples:**

Basic try/catch:
```
try {
    throw "oops";
} catch(e) {
    print e;
}
// prints: oops
```

Throw propagates through function calls:
```
fn fail() {
    throw "error from function";
}
try {
    fail();
    print "not reached";
} catch(e) {
    print "caught: " + e;
}
// prints: caught: error from function
```

Throw with integer value:
```
fn check(n) {
    if (n < 0) { throw n; }
    return n * 2;
}
try {
    print check(5);
    print check(-3);
} catch(e) {
    print "bad value: " + e;
}
// prints:
// 10
// bad value: -3
```

Nested try/catch:
```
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
// prints:
// inner caught: inner
// outer caught: rethrown
```

Code after try/catch continues normally:
```
try {
    throw "fail";
} catch(e) {
    print "handled";
}
print "continues";
// prints:
// handled
// continues
```
