We need two new major features for `repro-verify`. The specification has been updated in `/app/docs/spec_v2.md` with full details.

**Feature 1: Verification Policy Engine** — The manifest now supports an optional `policy` section with rule-based pass/fail criteria. Policy rules are evaluated after normal verification and can override the effective pass/fail result. There are four rule types: `allow_variance`, `min_consistency_rate`, `required_steps`, and `ignore_steps`.

Key integration requirements for the policy engine:
- When `policy` is defined in the manifest, the verification report JSON must include a top-level `policy_evaluation` object. This object must contain at minimum: `"policy_overall_status": "PASS"|"FAIL"|"ERROR"`. See spec_v2.md §13.5 for the complete schema.
- When `policy` is present, the process exit code must follow `policy_overall_status` (0 for PASS, 1 for FAIL, 2 for ERROR) instead of the raw verification result.
- When `policy` is absent from the manifest, there must be no `policy_evaluation` field in the report, and behavior is identical to v1.

**Feature 2: `diff` Subcommand** — A new `repro-verify diff <baseline.json> <current.json>` subcommand that compares two verification reports and produces a structured change analysis.

Key implementation requirements for the diff subcommand:
- The JSON output must contain a `step_changes` array sorted alphabetically by `step_id`. Each entry must have fields: `step_id` (string) and `change_type` (`"added"`, `"removed"`, `"modified"`, or `"unchanged"`).
- The JSON output must contain a `summary` object with integer fields: `steps_added`, `steps_removed`, `steps_modified`, `steps_unchanged`, `regressions`, `improvements`, `total_output_changes`. See spec_v2.md §14.2 for the full schema.
- If either input file is missing or invalid: exit with code 2 and print an error message to stderr.

Both features must integrate with the existing verification pipeline. Read the full spec_v2.md for all details.
