The `for..in` loop currently iterates over array *values*, but this is inconsistent with how most of the language's array operations work (indexing, `len`). Change `for..in` so it iterates over *indices* instead:

```
let arr = [10, 20, 30];
for (i in arr) {
    print i;        // prints 0, 1, 2  (not 10, 20, 30)
    print arr[i];   // prints 10, 20, 30
}
```

To preserve a convenient way to iterate over values, add a new `for..of` loop:

```
let arr = [10, 20, 30];
for (x of arr) {
    print x;   // prints 10, 20, 30
}
```

`for..of` has the same scoping, `break`, and `continue` behavior as `for..in` — the loop variable is local to the body and control flow keywords work as expected.

Two additional corrections to the type system:

1. **Mixed-type `+` with strings**: When either operand of `+` is a string, the other should be coerced to its string representation and the result should be string concatenation. Currently `"count: " + 5` silently produces `5` (both coerced to integer). After the fix: `"count: " + 5` produces `"count: 5"`, and `42 + " items"` produces `"42 items"`. Booleans coerce to `"true"` or `"false"`.

2. **String comparison operators**: `<`, `>`, `<=`, `>=` should perform lexicographic (byte-by-byte) comparison when both operands are strings. Currently all strings compare as equal because they get coerced to integer zero. After the fix: `"apple" < "banana"` is true, `"z" > "a"` is true, `"abc" <= "abd"` is true.
