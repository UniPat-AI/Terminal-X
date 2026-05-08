# Repro-Verify Specification v7

This document corrects one behavior from `spec_v4.md`/`spec_v5.md`.

All previous behavior remains unchanged unless explicitly overridden below.

---

## 21. Corrections to v5/v6 — Trend Overall Stability Calculation

### 21.1 Revised Overall Stability

The `overall_stability` field in the trend aggregate (Section 17.2) is corrected.

**Previous behavior:** Average of ALL steps' `stability` values, including steps that appear in only one report (which have a trivial `stability` of `1.0`).

**Corrected behavior:** Average of `stability` values only for steps with `appearances > 1` (steps that appear in two or more reports). Steps appearing in only one report are excluded from the average.

If no steps have `appearances > 1`, `overall_stability` is `1.0`.

**Rationale:** A step appearing in only one report has `stability = 1.0` by definition (zero transitions possible). Including these steps inflates the `overall_stability` metric and masks actual instability in multi-appearance steps.

**Example:**
- step-a: appears in 3 reports, PASS→FAIL→PASS (flaky, stability=0.0)
- step-b: appears in 1 report only (stability=1.0)

Previous `overall_stability`: (0.0 + 1.0) / 2 = 0.50
Corrected `overall_stability`: 0.0 / 1 = 0.0 (only step-a counts)

**Note:** Per-step `stability` values are unchanged. Only the aggregate `overall_stability` calculation changes. The `total_steps_tracked` still counts ALL unique steps (including single-appearance ones).
