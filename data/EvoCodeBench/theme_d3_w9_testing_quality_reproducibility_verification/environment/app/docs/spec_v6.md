# Repro-Verify Specification v6

This document extends `spec_v5.md` with one new feature added in v6.

All previous behavior remains unchanged unless explicitly overridden below.

---

## 20. Export Subcommand

### 20.1 Usage

```
repro-verify export <report.json>
```

Reads a verification report JSON file and exports the step-level data as CSV to stdout.

### 20.2 CSV Output Format

```
step_id,status,output_count
<id1>,<status1>,<count1>
<id2>,<status2>,<count2>
```

**Field details:**

- First line is always the header: `step_id,status,output_count`.
- One data line per step, in the same order as the report's `steps` array.
- `step_id`: The step's `id` field.
- `status`: The step's `status` field.
- `output_count`: Number of entries in the step's `outputs` array. If the step has no `outputs` field or the array is null, output count is `0`.
- No quotes around fields.
- No trailing whitespace or extra blank lines after the last data row.

### 20.3 Exit Codes

| Code | Meaning |
|------|---------|
| `0` | Export successful (including when the report has zero steps — just the header is output). |
| `2` | Error (file not found, invalid JSON, missing required fields). |

### 20.4 Input Validation

- The input file must exist and be valid JSON containing at minimum `manifest_name`, `overall_status`, and `steps` array.
- If validation fails, exit with code 2 and print to stderr:
  - `error: export file not found: <path>`
  - `error: invalid export input: <path>: <reason>`
