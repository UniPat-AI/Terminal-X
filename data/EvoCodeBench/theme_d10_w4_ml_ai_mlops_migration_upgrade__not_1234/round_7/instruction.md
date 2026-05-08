Add model ensemble inference support. An ensemble combines predictions from multiple models to produce a final result.

**Requirements:**

1. **`mlpipe ensemble create <name> --models <m1,m2,...> [--strategy <strategy>]`**: Create a named ensemble configuration.
   - Store ensemble config in `/app/models/ensembles/<name>.json`
   - The JSON format: `{"name": "...", "models": ["m1","m2",...], "strategy": "average"}`
   - Valid strategies: `average` (default), `max`, `min`
   - All models in the ensemble must exist in the registry. If any doesn't, exit 1 with "model not found: <name>"
   - All models must have the same number of output dimensions. If mismatch, exit 1 with "output dimension mismatch"
   - If ensemble name already exists, exit 1 with "ensemble already exists"

2. **`mlpipe ensemble list`**: List all ensembles.
   - Output one per line: `<name>  <strategy>  <model_count> models`
   - If no ensembles exist, print "no ensembles"

3. **`mlpipe ensemble run <name> --input <file> [--format csv|json]`**: Run ensemble inference.
   - Run inference through each model in the ensemble
   - All models must accept the same input features (validate this). If feature count mismatches between models, exit 1 with "feature mismatch"
   - Combine outputs using the ensemble strategy:
     - `average`: mean of all model outputs per row
     - `max`: maximum value across models per row per output
     - `min`: minimum value across models per row per output
   - Output format same as regular `mlpipe run` (csv or json)

4. **`mlpipe ensemble remove <name>`**: Delete an ensemble configuration.
   - Remove the JSON file
   - If not found, exit 1 with "ensemble not found"

**Error cases:**
- `ensemble create` with nonexistent model: exit 1, "model not found"
- `ensemble create` with existing name: exit 1, "already exists"  
- `ensemble run` with nonexistent ensemble: exit 1, "ensemble not found"
- `ensemble run` with feature mismatch: exit 1, "feature mismatch"
- `ensemble create` with output dim mismatch: exit 1, "output dimension mismatch"
