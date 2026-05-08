# Repro-Verify Specification v4

This document extends `spec_v3.md` with one new feature added in v4.

All v1, v2, and v3 behavior remains unchanged unless explicitly overridden below.

---

## 17. Trend Analysis Subcommand

### 17.1 Usage

```
repro-verify trend <report1.json> <report2.json> [report3.json ...]
```

Reads two or more verification report JSON files in chronological order (first argument = oldest, last argument = newest) and produces a trend analysis showing how per-step verification results change over time.

**Flags:**
| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--format` | string | `"json"` | Output format: `"json"` or `"text"`. |

### 17.2 JSON Output Schema

```json
{
  "trend_timestamp": "<RFC3339>",
  "report_count": <integer>,
  "step_trends": [
    {
      "step_id": "<string>",
      "statuses": ["PASS", null, "FAIL", ...],
      "first_seen_index": <integer>,
      "last_seen_index": <integer>,
      "status_changes": <integer>,
      "stability": <float>,
      "classification": "<stable|flaky|degrading|improving>"
    }
  ],
  "aggregate": {
    "total_steps_tracked": <integer>,
    "stable_count": <integer>,
    "flaky_count": <integer>,
    "degrading_count": <integer>,
    "improving_count": <integer>,
    "overall_stability": <float>
  }
}
```

**Field details:**

- `report_count`: Number of input report files.
- `step_trends`: One entry per unique step ID found across all reports. Sorted alphabetically by `step_id`.
- `statuses`: Array of length `report_count`. For each report (in input order), the status string of this step in that report, or `null` (JSON null) if the step is not present in that report.
- `first_seen_index`: 0-based index of the first report where this step appears (status is not null).
- `last_seen_index`: 0-based index of the last report where this step appears (status is not null).
- `status_changes`: Number of times the status changed between consecutive non-null entries. Only transitions between non-null statuses count. If a step appears in reports 0, 2, 4 (missing in 1, 3), compare status at index 0 with status at index 2, then index 2 with index 4.
- `stability`: Calculated as `1.0 - (status_changes / (appearances - 1))`, where `appearances` is the count of non-null entries in `statuses`. If `appearances <= 1`, stability is `1.0`.
- `classification`: Determined by the following rules applied in order:
  1. If `status_changes == 0`: `"stable"`
  2. If `status_changes >= 2`: `"flaky"`
  3. If `status_changes == 1` and the last non-null status has a **lower** rank than the first non-null status: `"degrading"`
  4. If `status_changes == 1` and the last non-null status has a **higher** rank than the first non-null status: `"improving"`

  Status ranks (higher is better): `PASS` = 4, `FAIL` = 3, `ERROR` = 2, `TIMEOUT` = 1, `SKIPPED` = 0.

**Aggregate fields:**
- `total_steps_tracked`: Total number of unique step IDs across all reports.
- `stable_count`: Number of steps with classification `"stable"`.
- `flaky_count`: Number of steps with classification `"flaky"`.
- `degrading_count`: Number of steps with classification `"degrading"`.
- `improving_count`: Number of steps with classification `"improving"`.
- `overall_stability`: Average of all steps' `stability` values. If `total_steps_tracked == 0`, `1.0`.

### 17.3 Text Output Format

```
Trend Analysis (<N> reports)
==========================
<step_id>  <classification>  [<s1>, <s2>, ...]  stability=<value>
...
---
<total> steps: <stable> stable, <flaky> flaky, <degrading> degrading, <improving> improving
Overall stability: <pct>%
```

- Each step on one line. Status values are comma-separated. Null entries display as `-`.
- Stability value is formatted to two decimal places (e.g., `0.50`, `1.00`).
- Overall stability percentage is formatted to one decimal place (e.g., `75.0%`, `100.0%`).
- Steps are listed in alphabetical order by `step_id`.

### 17.4 Exit Codes

| Code | Meaning |
|------|---------|
| `0` | No degrading or flaky steps detected. |
| `1` | At least one step is classified as `"degrading"` or `"flaky"`. |
| `2` | Error (file not found, invalid JSON, fewer than 2 report files). |

### 17.5 Input Validation

- At least two report files must be provided. If fewer than two arguments are given, exit with code 2 and print: `error: trend requires at least two report files`.
- Each file must exist, be valid JSON, and contain at minimum `manifest_name`, `overall_status`, and `steps` array. If any file fails validation, exit with code 2 and print to stderr:
  - `error: trend file not found: <path>`
  - `error: invalid trend input: <path>: <reason>`
