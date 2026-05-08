# minicc - A Mini Language Compiler

A bytecode compiler and stack-based virtual machine for the Mini programming language.

## Language Features

- Integer arithmetic (`+`, `-`, `*`, `/`, `%`)
- Comparison operators (`==`, `!=`, `<`, `>`, `<=`, `>=`)
- Logical operators (`&&`, `||`, `!`)
- Variables (`let x = expr;`)
- Assignment (`x = expr;`)
- Control flow (`if/else`, `while`)
- Functions (`fn name(params) { ... }`)
- Print statement (`print expr;`)
- String literals with escape sequences (`\n`, `\t`, `\\`, `\"`)
- Boolean literals (`true`, `false`)
- Array literals and indexing (`[1, 2, 3]`, `arr[0]`)
- Line comments (`// ...`)

## Building

```
make
```

## Usage

```
./minicc program.mini
```

## Operator Precedence (highest to lowest)

1. Unary: `-`, `!`
2. Multiplicative: `*`, `/`, `%`
3. Additive: `+`, `-`
4. Comparison: `==`, `!=`, `<`, `>`, `<=`, `>=`
5. Logical AND: `&&`
6. Logical OR: `||`

## Examples

```
// Fibonacci
fn fib(n) {
    if (n <= 1) {
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}

print fib(10);
```
