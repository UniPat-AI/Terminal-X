The specification has been updated in `/app/docs/spec_v4.md` with a new feature.

**Extension**: Add a `repro-verify trend <report1.json> <report2.json> [...]` subcommand that analyzes how verification results change over time across multiple chronologically ordered reports. It tracks per-step status history, calculates stability scores, and classifies each step as stable, flaky, degrading, or improving. See spec_v4.md section 17 for the complete specification.

Key integration requirements for the trend subcommand:
- Requires at least 2 report files. Reports are processed in command-line order (first = oldest).
- Each step's `statuses` array includes one entry per report (`null` if the step is absent from that report). Only transitions between consecutive non-null statuses count as changes.
- `stability` = `1.0 - (status_changes / (appearances - 1))` where `appearances` = count of non-null entries. If `appearances <= 1`, stability = `1.0`.
- Classification rules: `stable` (0 changes), `flaky` (>=2 changes), `degrading` (1 change, last rank < first rank), `improving` (1 change, last rank > first rank). Status rank: PASS=4 > FAIL=3 > ERROR=2 > TIMEOUT=1 > SKIPPED=0.
- Exit code `0` only when no degrading or flaky steps exist. Exit code `1` when any step is degrading or flaky. Exit code `2` for errors.
- JSON output field names: per-step: `step_id`, `statuses`, `first_seen_index`, `last_seen_index`, `status_changes`, `stability`, `classification`. Aggregate: `total_steps_tracked`, `stable_count`, `flaky_count`, `degrading_count`, `improving_count`, `overall_stability`.
