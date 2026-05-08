The specification has been updated in `/app/docs/spec_v5.md` with one correction and one new feature.

**Correction (Section 18)**: The trend subcommand's status ranks for classification are revised. The previous ranks (PASS=4, FAIL=3, ERROR=2, TIMEOUT=1, SKIPPED=0) are corrected to (PASS=4, TIMEOUT=3, ERROR=2, FAIL=1, SKIPPED=0). This changes how transitions between FAIL, ERROR, and TIMEOUT are classified as degrading or improving. For example, a step going from TIMEOUT to FAIL is now "degrading" (not improving), because FAIL has a lower rank than TIMEOUT. The diff subcommand ranks are NOT changed — only the trend subcommand ranks.

**Extension (Section 19)**: Add a `repro-verify slice <report.json> --status <STATUS> [--status <STATUS> ...]` subcommand that filters steps from a verification report by status. The `--status` flag can be repeated for OR matching.

Key integration requirements for the slice subcommand:
- The JSON output MUST contain: `source_file`, `manifest_name`, `filter_statuses` (array), `total_steps` (int), `matched_count` (int), and `steps` (array of filtered step objects with `id` and `status`).
- Exit code `0` when at least one step matches. Exit code `1` when no steps match (matched_count is 0). Exit code `2` for errors (file not found, invalid JSON, no --status flag).
- If no `--status` flag is provided, exit 2 with error: `error: slice requires at least one --status flag`.

Key requirements for the trend rank correction:
- Only the trend subcommand status ranks change. The new ranks are: PASS=4, TIMEOUT=3, ERROR=2, FAIL=1, SKIPPED=0.
- The diff subcommand continues to use its original ranks (PASS=4, FAIL=3, ERROR=2, TIMEOUT=1, SKIPPED=0).
- A TIMEOUT→FAIL transition should now be classified as "degrading" (not "improving").
- A FAIL→TIMEOUT transition should now be classified as "improving" (not "degrading").
