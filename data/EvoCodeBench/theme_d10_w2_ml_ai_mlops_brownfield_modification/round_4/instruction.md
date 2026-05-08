Pipeline steps produce output that currently requires explicit `capture_output` to make available downstream. This is clunky for simple cases — most of the time you just want to reference what a step printed.

Introduce automatic step output and timing references:
- `${steps.STEPNAME.output}` resolves to the trimmed stdout of that step after it completes successfully. For failed steps, the output reference resolves to empty string.
- `${steps.STEPNAME.duration}` resolves to the wall-clock duration of the step in seconds (e.g., `"0.15"`), formatted to two decimal places. Available for all completed steps, including failed and skipped ones (skipped steps have duration `"0.00"`).

These references work anywhere `${...}` substitution already works: in commands, conditions, environment variable values, and the default syntax `${steps.X.output:-fallback}`.

The existing `capture_output` mechanism continues to work independently — it captures into a named variable, while `.output` is always the raw trimmed stdout.
