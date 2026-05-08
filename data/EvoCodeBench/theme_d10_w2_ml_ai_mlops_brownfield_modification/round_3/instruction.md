The failure-cascading model is too rigid. If a metrics-collection step fails, it shouldn't bring down the entire pipeline.

Steps can now declare `allow_failure: true`. When such a step fails, its downstream dependents still execute normally instead of being marked as dependency-failed. Captured output from a failed allow_failure step is not set (same behavior as regex no-match). If the step succeeds, everything works as before.

Pipeline run status changes: if the only failures are allow_failure steps, the overall run status should be `succeeded_with_warnings` rather than `failed`. If any non-allow_failure step fails, the pipeline still fails as before.

Step conditions and commands can reference upstream step results via `${steps.STEPNAME.status}`, which resolves to `succeeded`, `failed`, or `skipped` after that step completes. This lets you build conditional error-handling flows — a notification step that only fires when training failed, or a cleanup step that always runs regardless of outcome.

Run output JSON should include a `warnings` array listing the names of steps that failed with allow_failure. The `warnings` array should be empty (not absent) when there are no warnings.
