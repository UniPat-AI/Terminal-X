# Repro-Verify Specification v3

This document extends `spec_v2.md` with corrections and one new feature added in v3.

All v1 and v2 behavior remains unchanged unless explicitly overridden below.

---

## 15. Corrections to v2

### 15.1 Policy Engine: Raw Status Preservation

**Correction**: Section 13.6 of spec_v2 stated that the raw `overall_status` is unchanged, but the requirement was not enforced strictly enough. This is now a hard requirement:

- The `overall_status` field in the verification report MUST always reflect the strict v1 verification result, regardless of any policy rules.
- A non-deterministic pipeline that would produce `overall_status: "FAIL"` under v1 rules MUST still show `overall_status: "FAIL"` even if a policy rule allows the variance.
- The policy engine affects ONLY:
  1. The `policy_evaluation` section of the report
  2. The process exit code
- Any implementation that modifies `overall_status` based on policy rules is incorrect.

### 15.2 Diff Subcommand: Exit Code on Regression

**Correction**: The diff subcommand exit code behavior (spec_v2 Section 14.5) must be strictly enforced:

- Exit code `1` MUST be returned when any step has a `status_transition` of type `"regression"` (i.e., when `summary.regressions >= 1`).
- Exit code `0` is returned ONLY when there are zero regressions, even if there are improvements or other changes.
- Exit code `2` is for errors (file not found, invalid JSON).

---

## 16. Summary Subcommand

### 16.1 Usage

```
repro-verify summary <report1.json> [report2.json ...]
```

Reads one or more verification report JSON files and produces a concise summary.

**Flags:**
| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--format` | string | `"json"` | Output format: `"json"` or `"text"`. |

### 16.2 JSON Output Schema

```json
{
  "summary_timestamp": "<RFC3339>",
  "reports": [
    {
      "file": "<path>",
      "manifest_name": "<string>",
      "manifest_version": "<string>",
      "overall_status": "<string>",
      "step_count": <integer>,
      "pass_count": <integer>,
      "fail_count": <integer>,
      "pass_rate": <float>
    }
  ],
  "aggregate": {
    "total_reports": <integer>,
    "total_steps": <integer>,
    "total_pass": <integer>,
    "total_fail": <integer>,
    "overall_pass_rate": <float>,
    "all_passing": <boolean>
  }
}
```

**Field details:**
- `reports`: One entry per input file, in the order provided on the command line.
- `file`: The file path as given on the command line.
- `step_count`: Total number of steps in the report.
- `pass_count`: Number of steps with status `"PASS"`.
- `fail_count`: Number of steps with status other than `"PASS"` (includes `"FAIL"`, `"ERROR"`, `"TIMEOUT"`, `"SKIPPED"`).
- `pass_rate`: `pass_count / step_count`, as a float between 0.0 and 1.0. If `step_count` is 0, `pass_rate` is 1.0.
- `aggregate.total_steps`: Sum of all `step_count` values.
- `aggregate.total_pass`: Sum of all `pass_count` values.
- `aggregate.total_fail`: Sum of all `fail_count` values.
- `aggregate.overall_pass_rate`: `total_pass / total_steps`. If `total_steps` is 0, 1.0.
- `aggregate.all_passing`: `true` if every report has `overall_status == "PASS"`, `false` otherwise.

### 16.3 Text Output Format

```
<manifest_name>@<version>  <overall_status>  <pass_count>/<step_count> steps  (<pass_rate_pct>%)
...
---
<total_reports> reports, <total_steps> total steps, <overall_pass_rate_pct>% pass rate
```

Each report is on one line. The pass rate percentage is formatted to one decimal place (e.g., `66.7%`, `100.0%`). Reports are listed in input order.

### 16.4 Exit Codes

| Code | Meaning |
|------|---------|
| `0` | All reports have `overall_status == "PASS"`. |
| `1` | At least one report has `overall_status != "PASS"`. |
| `2` | Error (file not found, invalid JSON, not a valid report, no arguments). |

### 16.5 Input Validation

- At least one report file must be provided. If no arguments are given, exit with code 2 and print: `error: summary requires at least one report file`.
- Each file must exist, be valid JSON, and contain at minimum `manifest_name`, `overall_status`, and `steps` array. If any file fails validation, exit with code 2 and print to stderr:
  - `error: summary file not found: <path>`
  - `error: invalid summary input: <path>: <reason>`
