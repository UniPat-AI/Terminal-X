Add a `--threshold <value>` flag to `drift-analysis`. When present, each analyzed tensor's result should include a `"drifting"` field: `true` if the tensor's `"max_change"` exceeds the threshold, `false` otherwise. The top-level result should include `"drift_threshold"` set to the threshold value and `"num_drifting_tensors"` counting how many analyzed tensors are drifting.

When combined with `--top-k`, the `"num_drifting_tensors"` count must reflect all analyzed tensors, not just those returned after top-k filtering. The `"drifting"` field should still appear on whatever tensors make it through the filter.

When `--threshold` is not provided, none of these three fields should appear in the output -- not even as `false` or `0`.
