Two changes are needed for `repro-verify`. The specification has been updated in `/app/docs/spec_v3.md` with full details.

**Corrections**: We discovered two behavioral issues that need to be fixed:
1. The policy engine incorrectly modifies the raw `overall_status` field in the verification report. The raw `overall_status` must always reflect the strict v1 verification result (e.g., `"FAIL"` for non-deterministic output), regardless of policy rules. Only the exit code and the `policy_evaluation` section should be affected by policy. See spec_v3.md section 15.1.
2. The diff subcommand does not correctly return exit code 1 when step regressions are detected. It must exit 1 whenever `summary.regressions >= 1`. See spec_v3.md section 15.2.

**Extension**: Add a new `repro-verify summary <report1.json> [report2.json ...]` subcommand that reads verification report files and produces a concise summary with per-report statistics and aggregate metrics. It supports `--format json` (default) and `--format text` output modes. See spec_v3.md section 16 for the complete specification.

Key integration requirements for the summary subcommand:
- The JSON output MUST contain a `reports` array (one entry per input file) and an `aggregate` object. Each report entry MUST include: `file`, `manifest_name`, `manifest_version`, `overall_status`, `step_count`, `pass_count`, `fail_count`, `pass_rate`. The aggregate MUST include: `total_reports`, `total_steps`, `total_pass`, `total_fail`, `overall_pass_rate`, `all_passing`.
- Exit code `0` ONLY when every report has `overall_status == "PASS"`. Exit code `1` when any report has `overall_status != "PASS"`. Exit code `2` for errors (missing file, invalid JSON, no arguments).
- Text output format: one line per report as `<name>@<version>  <status>  <pass>/<total> steps  (<pct>%)`, then a `---` separator line, then an aggregate line.
