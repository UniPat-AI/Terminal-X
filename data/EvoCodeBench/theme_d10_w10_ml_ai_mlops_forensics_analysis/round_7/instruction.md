Update `/app/docs/analysis_rules.md`, `/app/docs/output_schema.md`, and the implementation for the reworked anomaly severity classification system. The existing docs may not contain these changes yet, so use the contract below.

The previous 4-level system (`critical`, `high`, `medium`, `low`) is replaced with a 5-level system that adds an `info` level for non-actionable observations.

Severity order, from most severe to least severe, is:

```text
critical > high > medium > low > info
```

Key changes:
- Learning rate anomalies are now `info` severity (were `medium`) — they often reflect intentional schedule changes.
- Provenance chain breaks are now `medium` (were `high`) — missing parent checkpoints may simply not be in the evidence set.
- Training time gaps are now `info` (were `low`) — gaps between training steps are common during distributed training.
- Anomaly sort order now uses severity, then type alphabetically, then epoch, then step.

Use these severity assignments:

- `tensor_checksum_mismatch`: `critical`
- `header_checksum_mismatch`: `critical`
- `signature_invalid`: `critical`
- `loss_divergence`: `critical` if the increase ratio is greater than 5.0, otherwise `high`
- `gradient_spike`: `high` if the z-score is greater than 5.0, otherwise `medium`
- `metric_regression`: `high`
- `dataset_hash_inconsistency`: `high`
- `provenance_chain_break`: `medium`
- `lr_anomaly`: `info`
- `training_gap`: `info`

Sort detected anomalies by:

1. severity rank using the order above,
2. anomaly `type` alphabetically,
3. `epoch` ascending,
4. `step` ascending.

The `detect.summary.by_severity` object must include counts for the severities present in the returned anomaly list, including `info` when info-level anomalies are returned.

The `detect --filter-severity LEVEL` flag from the previous round must use the new 5-level severity order. For example:

- `--filter-severity critical` returns only `critical` anomalies.
- `--filter-severity high` returns only `critical` and `high` anomalies.
- `--filter-severity medium` returns `critical`, `high`, and `medium` anomalies, but not `low` or `info`.

Output structure remains the same, except for the changed severity values and the possible `info` key in `by_severity`.
