The specification has been updated in `/app/docs/spec_v7.md` with a correction to the trend subcommand.

**Correction (Section 21)**: The trend subcommand's `overall_stability` aggregate calculation is corrected. Previously it averaged ALL steps' stability values, including steps that appear in only 1 report (trivial stability=1.0). The corrected behavior: only average stability values for steps with `appearances > 1`. Steps appearing in only one report are excluded from the `overall_stability` average. If no steps have appearances > 1, `overall_stability` is `1.0`.

Key requirements:
- Only the aggregate `overall_stability` calculation changes. Per-step `stability` values are unchanged.
- `total_steps_tracked` still counts ALL unique steps (including single-appearance ones).
- A step appearing in only 1 report (stability=1.0 by definition) must NOT contribute to the `overall_stability` average.
- Example: step-a in 3 reports (flaky, stability=0.0) + step-b in 1 report (stability=1.0) → corrected overall_stability = 0.0 (only step-a counts), NOT 0.5.
