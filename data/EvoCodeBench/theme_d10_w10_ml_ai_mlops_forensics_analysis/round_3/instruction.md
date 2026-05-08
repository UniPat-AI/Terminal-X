The output schemas in `/app/docs/output_schema.md` have been corrected:

1. The `verify` command's checkpoint `issues` field is now an array of objects `{"type": string, "detail": string}` instead of plain strings. For example, a tensor checksum mismatch should appear as `{"type": "tensor_checksum_mismatch", "detail": "layer1.weight"}`.

2. The `detect` command's anomaly objects now include a `"checkpoint"` field (string, the checkpoint filename) when the anomaly is related to a specific checkpoint file. Timeline-based anomalies that are not checkpoint-specific should omit this field.

Update the implementation to match the corrected output schemas. All other functionality must remain unchanged.
