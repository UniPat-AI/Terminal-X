The `mlpipe` tool's binary weight format needs upgrading. Currently all models use format version 1 (the version field in the `MLPW` header is always `1`). You need to introduce format version 2 and provide migration tooling.

**Weight format v2 layout** (little-endian throughout):
```
Offset 0:  "MLPW" (4-byte magic)
Offset 4:  version     uint32 = 2
Offset 8:  num_features uint32
Offset 12: num_outputs  uint32
Offset 16: activation   uint32  (0=none, 1=sigmoid, 2=relu, 3=tanh)
Offset 20: weights      float64[num_features * num_outputs]
...        bias         float64[num_outputs]
```

Format v1 is the same as today (no activation field between num_outputs and weights).

**Requirements:**

1. **Backward-compatible loading**: `loadWeights` must handle both v1 and v2 files. When loading a v1 file, treat activation as 0 (none). When loading v2, read the activation field from the binary.

2. **`mlpipe migrate <model> [--activation <type>]`**: Convert a model's weights from v1 to v2 format. The `--activation` flag sets the activation type in the new file (default: `none`). Valid activation values: `none`, `sigmoid`, `relu`, `tanh`. If the model is already v2, print a message saying it's already migrated and exit 0. After migration, update `model.meta` to include `format_version=2`. The original weights.bin should be backed up as `weights.bin.v1bak` before overwriting.

3. **`mlpipe compat [--all]`**: Check migration compatibility. Without `--all`, list only models that need migration (format version 1). With `--all`, list all models with their current format version. Output one line per model: `<name> v<version> [needs_migration|current]`.

4. **Updated inference for v2 models**: After computing the raw linear output (sum of weight*input + bias) but before postprocessing, apply the model's activation function:
   - `none` (0): output unchanged (same as v1 behavior)
   - `sigmoid` (1): output = 1 / (1 + exp(-x))
   - `relu` (2): output = max(0, x)
   - `tanh` (3): output = tanh(x)

5. **`mlpipe info` update**: When displaying model info, include the format version and activation type (for v2 models).

Migration errors:
- If the model name doesn't exist in the registry: exit 1, print "model not found"
- If the model directory doesn't exist: exit 1, print "not found"
- If `--activation` value is invalid: exit 1, print "invalid activation"
