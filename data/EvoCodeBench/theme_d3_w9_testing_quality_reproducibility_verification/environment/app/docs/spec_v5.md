# Repro-Verify Specification v5

This document extends `spec_v4.md` with one correction and one new feature.

All v1, v2, v3, and v4 behavior remains unchanged unless explicitly overridden below.

---

## 18. Corrections to v4 — Trend Status Ranks

### 18.1 Revised Status Ranks

The status ranks used by the `trend` subcommand (Section 17.2) for `classification` are revised:

**Previous (v4) ranks:**
| Status | Rank |
|--------|------|
| `PASS` | 4 |
| `FAIL` | 3 |
| `ERROR` | 2 |
| `TIMEOUT` | 1 |
| `SKIPPED` | 0 |

**Corrected (v5) ranks:**
| Status | Rank |
|--------|------|
| `PASS` | 4 |
| `TIMEOUT` | 3 |
| `ERROR` | 2 |
| `FAIL` | 1 |
| `SKIPPED` | 0 |

**Rationale:** A `TIMEOUT` indicates the step ran but exceeded its time limit — it was closer to completing. A `FAIL` indicates the step produced incorrect results — a fundamental correctness issue. `ERROR` represents an unrecoverable runtime error, between the two.

This correction affects the `classification` field for any trend entries involving transitions between `FAIL`, `ERROR`, and `TIMEOUT`. The `stability` calculation is unaffected because it only counts status changes, not their direction.

**Note:** The `diff` subcommand (Section 14) uses its own status rank map for determining regressions/improvements. The diff ranks are **unchanged** and remain as defined in v2: `PASS` > `FAIL` > `ERROR` > `TIMEOUT` > `SKIPPED`.

---

## 19. Slice Subcommand

### 19.1 Usage

```
repro-verify slice <report.json> --status <STATUS> [--status <STATUS> ...]
```

Reads a verification report JSON file and extracts only the steps matching the specified status filter(s). The `--status` flag can be provided multiple times for OR matching.

### 19.2 JSON Output Schema

```json
{
  "source_file": "<string>",
  "manifest_name": "<string>",
  "filter_statuses": ["<STATUS1>", "<STATUS2>"],
  "total_steps": <integer>,
  "matched_count": <integer>,
  "steps": [
    {
      "id": "<string>",
      "status": "<string>"
    }
  ]
}
```

**Field details:**

- `source_file`: The path of the input report file (as provided on the command line).
- `manifest_name`: The `manifest_name` from the input report.
- `filter_statuses`: Array of status strings that were used as filters, in the order provided.
- `total_steps`: Total number of steps in the original report.
- `matched_count`: Number of steps matching any of the filter statuses.
- `steps`: Array of step objects from the report that match the filter. Each step object contains at minimum the `id` and `status` fields. Steps are listed in the same order as they appear in the original report.

### 19.3 Exit Codes

| Code | Meaning |
|------|---------|
| `0` | At least one step matched the filter. |
| `1` | No steps matched the filter (matched_count is 0). |
| `2` | Error (file not found, invalid JSON, no `--status` flag provided). |

### 19.4 Input Validation

- At least one `--status` flag must be provided. If no `--status` flag is given, exit with code 2 and print to stderr: `error: slice requires at least one --status flag`.
- The input file must exist and be valid JSON containing at minimum `manifest_name`, `overall_status`, and `steps` array. If validation fails, exit with code 2 and print to stderr:
  - `error: slice file not found: <path>`
  - `error: invalid slice input: <path>: <reason>`
