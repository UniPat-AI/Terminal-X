# Repro-Verify Specification v2

This document extends `spec_v1.md` with two major features added in v2:

1. **Verification Policy Engine** — rule-based pass/fail criteria
2. **`diff` Subcommand** — compare two verification reports

All v1 behavior remains unchanged unless explicitly overridden below.

---

## 13. Verification Policy Engine

### 13.1 Policy Section in Manifest

The manifest gains an optional `policy` section:

```json
{
  "policy": {
    "default_action": "strict",
    "rules": [
      {
        "id": "<string>",
        "type": "<string>",
        "params": { ... },
        "action": "allow"
      }
    ]
  }
}
```

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `policy` | object | no | — | If absent, strict verification applies (identical to v1 behavior). |
| `policy.default_action` | string | no | `"strict"` | `"strict"`: all outputs must match. `"lenient"`: treat non-determinism as warnings unless a rule specifically requires a match. |
| `policy.rules` | array | yes (if policy present) | — | Ordered list of policy rules. Rules are evaluated in order; the **first matching rule** for a given step/output determines the action. |

### 13.2 Rule Schema

```json
{
  "id": "<string>",
  "type": "<string>",
  "params": { ... },
  "action": "<string>"
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `id` | string | yes | Unique rule identifier. Must match `^[a-z][a-z0-9_-]{0,63}$`. |
| `type` | string | yes | Rule type (see below). |
| `params` | object | yes | Type-specific parameters. |
| `action` | string | yes | `"allow"`, `"warn"`, or `"require"`. |

### 13.3 Rule Types

#### `allow_variance`

Allows specific outputs to be non-deterministic without failing verification.

**Params:**
```json
{
  "output_pattern": "<glob pattern>"
}
```

`output_pattern` is a glob pattern matched against output file paths (e.g., `"*.log"`, `"tmp/*"`). Uses `filepath.Match` semantics.

**Behavior:** For outputs matching the pattern: if the output is non-deterministic (different across passes) or has a reference mismatch, and the rule's action is `"allow"`, the step's effective status changes from `FAIL` to `PASS` (for that output). If action is `"warn"`, the status stays `FAIL` but a warning is emitted. If action is `"require"`, the output **must** be non-deterministic (if it's actually consistent, the rule marks it as a policy violation).

#### `min_consistency_rate`

Requires that at least a specified fraction of passes produce identical output, but does not require 100% consistency.

**Params:**
```json
{
  "rate": <float>,
  "step_pattern": "<glob pattern>"
}
```

- `rate`: A float between 0.0 and 1.0. For example, `0.75` means at least 75% of passes must agree.
- `step_pattern`: Glob pattern matching step IDs. Use `"*"` for all steps.

**Behavior:** For each output of matching steps, compute the **majority rate**: the fraction of passes that produced the most common fingerprint. If `majority_rate >= rate` and action is `"allow"`, treat the output as effectively consistent. If `majority_rate < rate` and action is `"require"`, it's a policy violation.

**Majority rate computation:** Given N passes and fingerprints f1..fN, count occurrences of each unique fingerprint. The majority rate is `max_count / N`. For single-pass verification, majority rate is always 1.0.

#### `required_steps`

Specifies that only certain steps are required to pass; failures in other steps don't affect the overall policy status.

**Params:**
```json
{
  "steps": ["<step_id>", ...]
}
```

**Behavior:** When evaluating policy_overall_status:
- If action is `"require"`: all listed steps must have status PASS (after other policy rules). If any listed step is FAIL/ERROR/TIMEOUT, overall policy status is FAIL/ERROR.
- If action is `"allow"`: unlisted steps that are FAIL/ERROR are forgiven — they don't affect policy_overall_status. Listed steps still follow normal rules.

#### `ignore_steps`

Completely ignores certain steps in policy evaluation.

**Params:**
```json
{
  "steps": ["<step_id>", ...]
}
```

**Behavior:** Steps in the list are excluded from policy_overall_status computation entirely, regardless of their actual status.

### 13.4 Policy Evaluation Flow

1. **Normal verification** runs first (exactly as v1), producing raw step statuses and output results.
2. **Rule evaluation** in order:
   - For each rule, identify which steps/outputs it matches.
   - Apply the rule's effect based on its action:
     - `"allow"`: If matched and the condition is satisfied, change the effective status of affected outputs/steps from FAIL→PASS.
     - `"warn"`: If matched and the condition is satisfied, keep status but add a warning.
     - `"require"`: If matched and the condition is NOT satisfied, mark as policy violation (FAIL).
   - First matching rule wins for each output — subsequent rules don't override.
3. **Recompute `policy_overall_status`:**
   - After applying all rules, compute effective step statuses:
     - A step is effectively PASS if all its outputs are effectively PASS (or it had no outputs / was SKIPPED).
     - A step is effectively FAIL if any output is effectively FAIL.
     - ERROR and TIMEOUT statuses are never changed by policy (they indicate execution failures, not verification results).
   - Under `"strict"` default: all steps (except those matched by `ignore_steps`) must be effectively PASS for policy_overall_status=PASS.
   - Under `"lenient"` default: all steps with no matching rule that are FAIL become WARN (not FAIL), so policy_overall_status is PASS unless a `"require"` rule is violated.

### 13.5 Report Additions

The verification report gains a `policy_evaluation` section (only present when `policy` is defined in manifest):

```json
{
  "policy_evaluation": {
    "policy_overall_status": "PASS" | "FAIL" | "ERROR",
    "default_action": "strict" | "lenient",
    "rules_evaluated": [
      {
        "rule_id": "<string>",
        "rule_type": "<string>",
        "matched_steps": ["<step_id>", ...],
        "matched_outputs": ["<path>", ...],
        "action": "allow" | "warn" | "require",
        "effect": "applied" | "not_applicable" | "violation",
        "details": "<string>"
      }
    ],
    "effective_step_statuses": {
      "<step_id>": "PASS" | "FAIL" | "ERROR" | "SKIPPED" | "TIMEOUT"
    },
    "warnings": ["<string>", ...]
  }
}
```

- `rules_evaluated`: One entry per rule showing what it matched and its effect.
  - `"applied"`: The rule matched and changed something (allowed a variance, etc.)
  - `"not_applicable"`: The rule didn't match anything or its condition wasn't relevant.
  - `"violation"`: A `"require"` rule's condition was not met.
- `effective_step_statuses`: Map of step ID to effective status after policy rules. Only includes steps whose effective status differs from raw status, or steps explicitly matched by a rule.
- `warnings`: Human-readable warning messages from `"warn"` action rules.

### 13.6 Exit Code with Policy

When a policy is present, the exit code follows `policy_overall_status`:
- 0: `policy_overall_status` is PASS
- 1: `policy_overall_status` is FAIL
- 2: `policy_overall_status` is ERROR, or manifest validation error

The raw `overall_status` in the report body is **unchanged** from v1 behavior — it still reflects the strict verification result. The policy only affects exit code and the separate `policy_evaluation` section.

### 13.7 Policy Validation Errors

| Error | Message |
|-------|---------|
| Duplicate rule ID | `error: duplicate policy rule id: "<id>"` |
| Unknown rule type | `error: unknown policy rule type: "<type>"` |
| Invalid action | `error: invalid policy action: "<action>" (must be "allow", "warn", or "require")` |
| Invalid default_action | `error: invalid default_action: "<value>" (must be "strict" or "lenient")` |
| Invalid rate | `error: invalid min_consistency_rate: rate must be between 0.0 and 1.0` |
| Unknown step in required_steps | `error: unknown step in policy rule "<rule_id>": "<step_id>"` |
| Unknown step in ignore_steps | `error: unknown step in policy rule "<rule_id>": "<step_id>"` |
| Missing required params | `error: policy rule "<rule_id>" missing required param: "<param>"` |

---

## 14. `diff` Subcommand

### 14.1 Usage

```
repro-verify diff <baseline.json> <current.json> [flags]
```

Compares two verification reports and outputs a structured change analysis.

**Flags:**
| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--format` | string | `"json"` | Output format: `"json"` or `"text"`. |

### 14.2 JSON Output Schema

```json
{
  "baseline": {
    "manifest_name": "<string>",
    "manifest_version": "<string>",
    "overall_status": "<string>",
    "timestamp": "<string>"
  },
  "current": {
    "manifest_name": "<string>",
    "manifest_version": "<string>",
    "overall_status": "<string>",
    "timestamp": "<string>"
  },
  "comparison_timestamp": "<RFC3339>",
  "status_transition": {
    "from": "PASS" | "FAIL" | "ERROR",
    "to": "PASS" | "FAIL" | "ERROR",
    "type": "regression" | "improvement" | "unchanged"
  },
  "step_changes": [
    {
      "step_id": "<string>",
      "change_type": "added" | "removed" | "modified" | "unchanged",
      "baseline_status": "<string>" | null,
      "current_status": "<string>" | null,
      "status_transition": "regression" | "improvement" | "unchanged" | null,
      "output_changes": [
        {
          "path": "<string>",
          "change_type": "added" | "removed" | "fingerprint_changed" | "consistency_changed" | "reference_changed" | "unchanged",
          "details": {
            "baseline_fingerprints": ["<fp>", ...] | null,
            "current_fingerprints": ["<fp>", ...] | null,
            "baseline_consistent": <boolean> | null,
            "current_consistent": <boolean> | null,
            "baseline_reference_match": <boolean> | null,
            "current_reference_match": <boolean> | null
          }
        }
      ]
    }
  ],
  "summary": {
    "steps_added": <integer>,
    "steps_removed": <integer>,
    "steps_modified": <integer>,
    "steps_unchanged": <integer>,
    "regressions": <integer>,
    "improvements": <integer>,
    "total_output_changes": <integer>
  }
}
```

### 14.3 Comparison Logic

**Step matching:** Steps are matched by `step_id` between baseline and current.
- A step in current but not in baseline is `"added"`.
- A step in baseline but not in current is `"removed"`.
- A step in both is `"modified"` if any of its attributes changed, `"unchanged"` otherwise.

**Output matching:** Within matched steps, outputs are matched by `path`.
- Output change types:
  - `"added"`: Output in current but not baseline.
  - `"removed"`: Output in baseline but not current.
  - `"fingerprint_changed"`: The pass-1 fingerprint differs.
  - `"consistency_changed"`: The `cross_pass_consistent` value changed.
  - `"reference_changed"`: The `reference_match` value changed.
  - `"unchanged"`: No changes.
  - An output can only have one `change_type`. Priority: `added` > `removed` > `fingerprint_changed` > `consistency_changed` > `reference_changed` > `unchanged`.

**Status ordering for transition detection:**

```
PASS(4) > FAIL(3) > ERROR(2) > TIMEOUT(1) > SKIPPED(0)
```

- **Regression**: current status has lower rank than baseline status.
- **Improvement**: current status has higher rank than baseline status.
- **Unchanged**: same rank.

The `step_changes` array is sorted by `step_id` alphabetically.

**The `regressions` count** in summary is the number of steps where `status_transition` is `"regression"`. **The `improvements` count** is the number with `"improvement"`.

### 14.4 Text Output Format

```
Verification Report Diff
========================
Baseline: <name>@<version> (<status>) at <timestamp>
Current:  <name>@<version> (<status>) at <timestamp>
Overall:  <from> → <to> [<type>]

Step Changes:
  + <step_id> [<status>]                           # added
  - <step_id> [<status>]                           # removed
  ~ <step_id> [<old_status> → <new_status>]        # modified with status change
  = <step_id>                                       # unchanged
    Output: <path> — <change_type>                  # per output if modified

Summary: <added> added, <removed> removed, <modified> modified, <unchanged> unchanged
         <regressions> regressions, <improvements> improvements
```

Steps are listed in alphabetical order. Only modified steps show their output changes.

### 14.5 Exit Codes

| Code | Meaning |
|------|---------|
| `0` | No regressions detected. |
| `1` | At least one regression detected. |
| `2` | Error (file not found, invalid JSON, not a valid verification report). |

### 14.6 Input Validation

Both input files must be valid verification reports (containing at minimum `manifest_name`, `overall_status`, and `steps` array). If either file is missing, not valid JSON, or not a valid report, exit with code 2 and print to stderr:
- `error: diff baseline not found: <path>`
- `error: diff current not found: <path>`
- `error: invalid report: <path>: <reason>`
