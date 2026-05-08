When a step retries, there's no record of what happened on previous attempts — you just see the final outcome and a retry count. This makes debugging flaky steps much harder.

Add a `retry_history` field to the step run output. Each entry records one attempt:
- `attempt`: the attempt number (0-based)
- `error`: the error message from that attempt (empty string if the attempt succeeded)

The array should contain one entry per actual execution attempt. If the step succeeds on the first try (no retries), the array contains a single entry with attempt 0 and an empty error string. If retries are not configured for the step, the array still has one entry for the single actual attempt. If a step does not execute at all, for example because it is skipped by a condition or marked dependency-failed before running, its `retry_history` is an empty array. The `retry_history` field should always be present as an array (never null or absent).
