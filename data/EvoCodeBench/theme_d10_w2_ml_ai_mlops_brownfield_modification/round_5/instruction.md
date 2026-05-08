Pipeline conditions are too limited — you can only do simple equality checks. Real pipelines need richer logic for conditional execution.

Enhance the condition evaluation to support:
- `&&` (logical AND): both sub-conditions must be true. Example: `${mode} == prod && ${steps.validate.status} == succeeded`
- `||` (logical OR): at least one must be true. Example: `${steps.test.status} == failed || ${steps.test.status} == skipped`
- `contains` keyword: checks if the left side contains the right side as a substring. Example: `${steps.check.output} contains PASS`

Operator precedence: `&&` binds tighter than `||`. So `A || B && C` evaluates as `A || (B && C)`. Only simple expressions with one level of `&&`/`||` mixing are required — no parentheses or deeply nested expressions.

After variable substitution, if any unresolved `${...}` reference remains in the condition string, the condition evaluates to false (the step is skipped) rather than causing a runtime error. This handles forward-reference cases gracefully.
