`/app` contains `minicc`, a bytecode compiler and stack-based VM for a small programming language called Mini. It compiles `.mini` source files and executes them. Build with `make` in `/app`.

The test suite in `/app/tests/` has several programs with expected outputs, but some are failing. The programs prefixed with `todo_` demonstrate broken behavior:

- String escape sequences (`\n`, `\t`, `\\`, `\"`) are not being processed — the lexer copies backslash characters literally instead of interpreting them.
- Operator precedence is wrong — comparison operators (`==`, `!=`, `<`, `>`, `<=`, `>=`) are parsed at the same level as `+`/`-`, so `a + b == c` is mis-parsed as `a + (b == c)` instead of `(a + b) == c`.
- Nested function calls used as arguments corrupt the stack — `add(double(3), triple(2))` produces wrong results because the call frame's base pointer doesn't account for intermediate return values from nested call expressions.

Fix these issues so all existing test programs produce correct output matching their `.expected` files.

Additionally, the language needs three new capabilities:

1. **`for` loops** with C-style syntax: `for (init; cond; step) { body }` where `init` is a `let` declaration or assignment, `cond` is an expression, and `step` is an assignment or expression. A variable declared with `let` in the initializer is scoped to the loop — it is not visible after the loop ends. If the initializer is a plain assignment to an existing variable, that variable retains its updated value after the loop. Support `break` to exit the innermost loop and `continue` to skip to the next iteration (both work in `while` and `for` loops). In a `for` loop, `continue` jumps to the step expression, then re-evaluates the condition.

2. **Compound assignment operators**: `+=`, `-=`, `*=`, `/=`, `%=`. These work on simple variables (both local and global), not array element access. `x += 5;` is equivalent to `x = x + 5;` but `+=` on strings performs concatenation. The other compound operators (`-=`, `*=`, `/=`, `%=`) only apply to integers.

3. **`for..in` array iteration**: `for (x in arr) { body }` iterates over each element of an array, binding the current element to a new local variable `x` on each iteration (scoped to the loop body). `break` and `continue` work inside `for..in` loops as well.

After the fixes and additions, running `./minicc <file>` on any test program should produce the expected output, and the new constructs should work correctly together — for instance, `break` inside a nested `for..in` within a `while` should only break the innermost loop, and compound assignments inside `for` loop steps should update variables correctly with the fixed precedence rules.
