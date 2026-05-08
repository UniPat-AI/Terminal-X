Implement the ML evaluation report engine defined in `/app/docs/spec_v1.md`.

The spec defines a CLI tool called `mlreport` with two subcommands: `evaluate` (compute metrics from raw predictions and generate reports) and `compare` (compare two model evaluations and detect regressions). The tool must handle all three task types (binary classification, multiclass classification, regression), produce both Markdown and JSON reports, and enforce compound regression rules during comparison. All computation rules, formatting, and CLI semantics are in the spec.
