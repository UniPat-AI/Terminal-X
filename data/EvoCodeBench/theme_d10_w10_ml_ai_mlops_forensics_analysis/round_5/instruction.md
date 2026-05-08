The query language specification and parser must be corrected to support parenthesized expressions and a `NOT` operator. Update `/app/docs/analysis_rules.md` and the query implementation to use the grammar and behavior below.

- `NOT` is a prefix operator with the highest precedence. `NOT epoch == 0` excludes all epoch-0 entries.
- Parentheses `(` `)` allow grouping: `(step < 5 OR step > 95) AND epoch == 0` now works correctly.

The corrected query grammar is:

```text
query      := or_expr
or_expr    := and_expr ("OR" and_expr)*
and_expr   := not_expr ("AND" not_expr)*
not_expr   := "NOT" not_expr | atom
atom       := "(" or_expr ")" | condition
condition  := field COMP_OP value
COMP_OP    := ">" | "<" | ">=" | "<=" | "==" | "!="
field      := "step" | "epoch" | "loss" | "lr" | "grad_norm" | "acc" | "event" | "ts"
value      := NUMBER | QUOTED_STRING | TIMESTAMP
```

Operator precedence must be:

1. `NOT` highest precedence, as a prefix operator.
2. `AND` binds tighter than `OR`.
3. Parentheses override the default precedence.

Examples:

- `NOT epoch == 0` parses as `NOT (epoch == 0)`.
- `loss > 1.0 OR NOT grad_norm > 5.0 AND epoch == 3` parses as `loss > 1.0 OR ((NOT (grad_norm > 5.0)) AND epoch == 3)`.
- `(step < 5 OR step > 95) AND epoch == 0` first groups the `OR`, then applies the `AND`.

Malformed parenthesized queries, such as `(step < 5` or `step < 5)`, are invalid query syntax and must exit non-zero with an error on stderr.

Update the query parser to match the corrected specification. All existing query syntax must continue to work.
