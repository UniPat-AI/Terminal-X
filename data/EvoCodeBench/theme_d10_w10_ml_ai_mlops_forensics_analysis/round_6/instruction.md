Update the documentation and implementation for the `detect` command. The existing docs may not contain these changes yet, so use the contract below.

1. Update `/app/docs/output_schema.md` and the JSON implementation for `detect`: every anomaly object now includes a top-level `"evidence"` field.

   - `evidence` is a sibling of `id`, `type`, `severity`, `details`, and `source`; do not put it inside `details`.
   - For timeline-based anomalies such as `gradient_spike` and `loss_divergence`, `evidence` contains `"window_values"`, an array of up to 5 preceding metric values at the point of anomaly detection.
   - For `gradient_spike`, `window_values` should contain preceding `grad_norm` values.
   - For `loss_divergence`, `window_values` should contain preceding `loss` values.
   - For other timeline-based anomalies, include `"window_values"` as an array when meaningful; an empty array is acceptable if no preceding metric window is available.
   - Checkpoint-based anomalies, such as `tensor_checksum_mismatch`, must have an empty evidence object: `"evidence": {}`.

2. Update `/app/docs/spec.md` and the CLI implementation with two new `detect` flags:

   - `--format csv`: when set to `csv`, the `detect` command outputs CSV instead of JSON. The CSV header must be exactly:

     ```text
     id,type,severity,epoch,step,source,checkpoint
     ```

     Output one header row followed by one data row per anomaly. Each data row must have 7 comma-separated fields in that order. Leave `epoch`, `step`, or `checkpoint` empty when the anomaly does not have that field.

   - `--filter-severity LEVEL`: for the `detect` command only, filters anomalies to show only those at the specified severity level or above. Severity order is:

     ```text
     critical > high > medium > low
     ```

     For example, `--filter-severity high` shows only `critical` and `high` anomalies, while `--filter-severity critical` shows only `critical` anomalies. The returned JSON summary must reflect the filtered anomaly list.

Update the implementation accordingly. JSON output structure for all other commands remains unchanged.
