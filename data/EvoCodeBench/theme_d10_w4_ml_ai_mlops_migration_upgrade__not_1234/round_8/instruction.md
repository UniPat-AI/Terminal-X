**Conflict + Extension**: The ensemble system needs rework. Ensembles should support weighted averaging, and their storage format changes.

**Conflict - Weighted ensemble strategy:**
The `average` strategy now accepts optional weights via `--weights <w1,w2,...>` flag on `ensemble create`. Weights are stored in the config JSON as a `"weights"` array. During `ensemble run`, weighted average = sum(weight_i * output_i) / sum(weights). If no weights specified, all weights default to 1.0 (equal weighting, same as before). Weights must be positive numbers. The number of weights must match the number of models.

**Extension - `mlpipe ensemble info <name>`:**
Show ensemble details:
- Name
- Strategy
- Models (listed one per line with weight if weighted)
- Created date (store in config as `created` field)

Output format:
```
Name:     <name>
Strategy: <strategy>
Models:
  <model1> (weight: <w1>)
  <model2> (weight: <w2>)
```

**Updated JSON format:**
```json
{
  "name": "...",
  "models": ["m1", "m2"],
  "strategy": "average",
  "weights": [0.7, 0.3],
  "created": "2024-06-01"
}
```

**Error cases:**
- `--weights` with wrong count: exit 1, "weight count mismatch"
- `--weights` with non-positive value: exit 1, "weights must be positive"
- `ensemble info` not found: exit 1, "ensemble not found"
