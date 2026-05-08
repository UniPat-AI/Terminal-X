The `mlpipe` tool needs portable model export and import capabilities. Currently, models exist only as binary weight files + config files on disk — there's no way to share, archive, or restore models in a human-readable format.

**Requirements:**

1. **`mlpipe export <model> --output <path>`**: Export a model to a self-contained JSON file. The JSON must include:
   - `name`: model name
   - `type`: model type from metadata
   - `version`: model version from metadata
   - `format_version`: weight format version (1 or 2)
   - `features`: number of features (integer)
   - `outputs`: number of outputs (integer)
   - `activation`: activation name string ("none", "sigmoid", "relu", "tanh") — for v1 models, always "none"
   - `weights`: 2D array of floats (outer dimension = outputs, inner = features). For a model with 4 features and 1 output, this is `[[w0, w1, w2, w3]]`
   - `bias`: array of floats (length = outputs)
   - `pipeline`: object containing preprocessing and postprocessing config:
     - `normalize`: boolean
     - `scale_range`: [min, max] array
     - `missing_strategy`: string
     - `round_digits`: integer
     - `clip_range`: [min, max] array

   The `--output` path must end in `.json`. If it doesn't, append `.json` automatically.

2. **`mlpipe import <path> [--name <name>]`**: Import a model from a JSON export file. This must:
   - Read the JSON file
   - Create a new model directory under `/app/models/<name>/`
   - Write `weights.bin` in the format indicated by `format_version` (v1 or v2)
   - Write `model.meta` with appropriate fields
   - Write `pipeline.cfg` with the pipeline configuration
   - Register the model in the registry
   - If `--name` is not specified, use the name from the JSON file
   - If a model with that name already exists in the registry, exit 1 with "model already exists"

3. **`mlpipe clone <model> <new_name>`**: Create an independent deep copy of a model:
   - Copy all files from the source model directory to `/app/models/<new_name>/`
   - Update `model.meta` in the clone to reflect the new name
   - Register the clone in the registry
   - If `<new_name>` already exists, exit 1 with "model already exists"
   - If source model not found, exit 1 with "not found"

4. **Round-trip fidelity**: Export followed by import must produce a model that gives identical inference results to the original.

**Error cases:**
- `export` with nonexistent model: exit 1, "not found"
- `import` with nonexistent file: exit 1, "file not found" or "no such file"
- `import` with invalid JSON: exit 1, "invalid" in error message
- `clone` source not found: exit 1, "not found"
- `clone`/`import` target name conflict: exit 1, "already exists"
